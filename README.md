# LAN Sync — локальная автосинхронизация файлов, контактов и паролей (Windows + Android)

Единая кодовая база Flutter (Dart) для автоматической защищённой синхронизации новых файлов,
контактов и паролей по категориям между ПК (Windows 10/11) и смартфоном (Android 10–16, API 29–36)
в одной локальной сети Wi‑Fi/LAN без облачных серверов.

## Стек

- **Flutter 3.50.3 / Dart 3.14.3**, Material 3 (`material_ui`), `flutter_riverpod`
- **Drift 2.36 + SQLite 3.9 (SQLCipher)** — нативная библиотека собирается build hooks пакета `sqlite3` 3.x;
  в `pubspec.yaml` включён `hooks.user_defines.sqlite3.source: sqlcipher`, база шифруется ключом из
  защищённого хранилища ОС (`PRAGMA key`), существующая открытая БД автоматически перешифровывается
  через `sqlcipher_export`
- **Криптография**: `cryptography` (Ed25519, X25519, AES-256-GCM, HKDF, PBKDF2, Argon2id), `crypto` (потоковый SHA-256), `flutter_secure_storage`
- **Сеть**: `bonsoir` (mDNS `_lansync._tcp`), `shelf` + `shelf_web_socket`, `web_socket_channel`, `http`, `dartssh2` (SFTP-цели бэкапа по SSH)
- **Платформы**: `local_auth`, `flutter_contacts`, `mobile_scanner`, `qr_flutter`, `permission_handler`,
  `file_picker`, `network_info_plus`, `battery_plus`, `receive_sharing_intent`, `flutter_foreground_task`,
  `tray_manager`, `window_manager`, `launch_at_startup`, `path_provider`, `path`, `desktop_drop` (drag-and-drop),
  `record` + `audioplayers` (голосовые сообщения), `video_player` (видео-предпросмотр),
  `flutter_webrtc` (E2EE видеозвонки 1:1, DTLS-SRTP)

> Совместимость версий: `bonsoir 7.1.5`, `network_info_plus 8.2.1` и `battery_plus 7.1.2` подобраны так,
> чтобы все три пакета использовали `dbus 0.7` / `nm 0.5` / `upower 0.7` (более новые версии `bonsoir` и
> `network_info_plus` требуют `dbus 0.8`, ещё не поддерживаемый `battery_plus`).

## Инструменты разработки (OpenCode)

В репозитории настроено рабочее окружение агента OpenCode V2 (`opencode.json`, `AGENTS.md`, `.opencode/`):

- **LSP и форматирование Dart** — `dart language-server --protocol=lsp` и `dart format` (полный путь к Dart SDK
  в `D:\tools\flutter`; Flutter/Dart также добавлены в пользовательский `PATH`).
- **MCP Context7** — актуальная документация библиотек (Flutter/Dart/Drift и др.).
- **Веб-поиск** — встроенный `websearch` (провайдер `tinyfish`); проектный плагин `.opencode/plugins/lan-sync-tools.ts`
  дополнительно добавляет Flutter/Dart в `PATH` shell-команд и резервный поисковый провайдер `lan-sync-search`
  (публичные SearXNG-инстансы).
- **Навыки** (`.opencode/skills/`): `lan-sync-dev` (архитектура и правила разработки), `lan-sync-release`
  (чек-лист релиза), `lan-sync-testing` (тесты и CI), `lan-sync-ui` (дизайн-система и UI-чек-лист),
  `lan-sync-security` (аудит безопасности); глобально доступны `opencode`, `frontend-design`, `no-slop-ui`,
  `a11y-debugging`, `chrome-devtools`, `playwright-cli`, `context7:context7-mcp`.
- **Команды** (`.opencode/commands/`): `/check` (полный quality gate), `/release` (выпуск версии),
  `/ui-review` (UI/UX-аудит), `/security-review` (аудит безопасности), `/fix-ci` (разбор упавшего CI),
  `/max` (режим максимального выполнения: параллельные субагенты, полная доводка, проверки, пуш и зелёный CI).
- **Плагины дизайна** — `opencode-design-system` и `@frontendxlab/opencode-visual-inspector`.

## Дерево проекта

```text
D:\NahemShare
├─ pubspec.yaml                         # зависимости и ассеты
├─ pubspec.lock
├─ analysis_options.yaml
├─ README.md
├─ assets/
│  └─ tray_icon.ico                     # иконка трея Windows
├─ scripts/
│  └─ setup_windows_firewall.ps1        # TCP 48720 + UDP 5353, только профиль Private
├─ android/
│  ├─ settings.gradle.kts, build.gradle.kts, gradle.properties, gradlew(.bat), gradle/wrapper/…
│  └─ app/
│     ├─ build.gradle.kts               # minSdk 29, targetSdk 36
│     └─ src/main/
│        ├─ AndroidManifest.xml         # все права, Share Intent (SEND / SEND_MULTIPLE), dataSync-служба
│        ├─ kotlin/com/lansync/lan_sync/MainActivity.kt
│        └─ res/…                       # иконки, темы, launch background
├─ windows/
│  ├─ CMakeLists.txt, flutter/…         # сгенерированная обвязка Flutter Windows
│  └─ runner/
│     ├─ flutter_window.cpp / .h        # MethodChannel "lan_sync/native": getFreeSpace (GetDiskFreeSpaceExW)
│     └─ main.cpp, win32_window.*, Runner.rc, resources/…
├─ lib/
│  ├─ main.dart                         # инициализация БД, сервисов, транспорта, фоновых служб, ProviderScope
│  ├─ app.dart                          # MaterialApp + тема + LanSyncRoot
│  ├─ core/
│  │  ├─ auth/auth_service.dart         # биометрия, PIN, автоблокировка, FLAG_SECURE
│  │  ├─ crypto/
│  │  │  ├─ crypto_service.dart         # Ed25519+X25519, сессионный ключ, AES-256-GCM, PIN, Recovery Key, SHA-256
│  │  │  └─ secret_store.dart           # SecretStore: flutter_secure_storage / InMemory
│  │  ├─ database/
│  │  │  ├─ app_database.dart           # Drift: 8 таблиц ТЗ + ContactRecords, KeyValueStore; сиды
│  │  │  └─ app_database.g.dart         # сгенерировано build_runner (drift_dev)
│  │  ├─ models/
│  │  │  ├─ enums.dart                  # FileCategory, SyncDirection, EnginePhase, …
│  │  │  ├─ file_models.dart            # ManifestEntry, TransferProgress, CleanupPlan, DiagnosticItem, …
│  │  │  └─ contact_models.dart         # ContactRecord, детерминированное слияние контактов
│  │  └─ utils/
│  │     ├─ path_sanitizer.dart         # санитайзер имён/путей Windows, длинные пути, conflict-имена
│  │     ├─ native_bridge.dart          # MethodChannel "lan_sync/native"
│  │     ├─ device_conditions.dart      # PowerInfoProvider (battery_plus), DiskSpaceService
│  │     └─ clipboard_port.dart         # ClipboardPort (системный / InMemory)
│  ├─ network/
│  │  ├─ discovery/discovery_service.dart      # mDNS, MulticastLock, fallback lastIp, доверенные Wi-Fi
│  │  ├─ pairing/pairing_service.dart          # QR + 6-значный код (2 мин), challenge-response, TOFU
│  │  ├─ diagnostics/network_diagnostics_service.dart
│  │  └─ transport/
│  │     ├─ protocol.dart               # порт 48720, кадры, подписи handshake/pairing
│  │     ├─ rate_limiter.dart           # Token Bucket
│  │     ├─ secure_connection.dart      # E2EE WebSocket: handshake, RPC, события, чанки
│  │     ├─ transport_server.dart       # shelf + WebSocket (/ws, /pair)
│  │     ├─ transport_client.dart
│  │     ├─ file_transfer.dart          # чанки 2 МБ, .part-докачка, SHA-256, атомарное переименование
│  │     └─ peer_lookup.dart            # PairedDevices ↔ deviceId (хеш Ed25519)
│  ├─ sync/
│  │  ├─ scanner/file_scanner.dart      # классификатор, Ignore-фильтр, инкрементальный индекс, Directory.watch
│  │  ├─ engine/sync_engine.dart        # движок дельт, направления, батарея/диск, корзина, конфликты
│  │  ├─ cleaner/storage_cleaner_service.dart  # «Освободить место на телефоне» (сверка SHA-256 с ПК)
│  │  ├─ clipboard/lan_clipboard_service.dart  # LAN Clipboard с автоочисткой
│  │  └─ background/
│  │     ├─ android_background_service.dart    # flutter_foreground_task (dataSync), Share Intent, мастер разрешений
│  │     ├─ auto_sync_coordinator.dart         # автосинхронизация в доверенной сети при найденном ПК
│  │     └─ windows_tray_service.dart          # трей, меню, сворачивание при закрытии, автозапуск
│  ├─ vault/
│  │  ├─ passwords/password_vault_service.dart # Vault, Recovery Key, CSV, .lsyncvault, синхронизация
│  │  └─ contacts/contacts_sync_service.dart   # flutter_contacts, vCard 3.0, .vcf-бэкапы, слияние
│  └─ ui/
│     ├─ theme.dart, ui_formatters.dart, providers.dart
│     ├─ app_shell.dart                 # LockScreen ↔ NavigationRail (Windows) / NavigationBar (Android)
│     ├─ auth/lock_screen.dart
│     ├─ dashboard/dashboard_screen.dart
│     ├─ settings/categories_screen.dart
│     ├─ settings/devices_security_screen.dart
│     ├─ vault_ui/passwords_contacts_screen.dart
│     ├─ logs/logs_screen.dart
│     └─ widgets/reauth_dialog.dart
└─ test/
   ├─ crypto_service_test.dart
   └─ pure_logic_test.dart
```

## Что реализовано по этапам ТЗ

### Этап 1 — каркас, нативная часть Android, БД и криптография

- `pubspec.yaml` со всеми требуемыми пакетами и dev-зависимостями `drift_dev`, `build_runner`.
- `android/app/src/main/AndroidManifest.xml`: права `INTERNET`, `ACCESS_NETWORK_STATE`, `ACCESS_WIFI_STATE`,
  `CHANGE_WIFI_MULTICAST_STATE`, `ACCESS_FINE_LOCATION`, `MANAGE_EXTERNAL_STORAGE`, `READ_MEDIA_IMAGES`,
  `READ_MEDIA_VIDEO`, `READ_CONTACTS`, `WRITE_CONTACTS`, `USE_BIOMETRIC`, `FOREGROUND_SERVICE`,
  `FOREGROUND_SERVICE_DATA_SYNC`, `POST_NOTIFICATIONS`, `RECEIVE_BOOT_COMPLETED`,
  `REQUEST_IGNORE_BATTERY_OPTIMIZATIONS` (+ `CAMERA`, `WAKE_LOCK`), intent-фильтры `ACTION_SEND` и
  `ACTION_SEND_MULTIPLE` (текст, изображения, видео, файлы) и служба `ForegroundService` с `foregroundServiceType="dataSync"`.
- `MainActivity.kt`: наследует `FlutterFragmentActivity`; MethodChannel `lan_sync/native` —
  `acquireMulticastLock` / `releaseMulticastLock` / `isMulticastLockHeld` (через `WifiManager.MulticastLock`),
  `setSecureFlag` (`FLAG_SECURE` + `setRecentsScreenshotEnabled(false)` на Android 13+),
  `getFreeSpace` (`StatFs.availableBytes` / `totalBytes`).
- `lib/core/database/app_database.dart`: Drift-таблицы `PairedDevices`, `SyncRules`, `FileIndex`, `SyncLogs`,
  `PasswordEntries`, `TrustedNetworks`, `AppSettings`, `IgnorePatterns` (все указанные поля), а также
  `ContactRecords` и `KeyValueStore`. Сиды: настройки по умолчанию (20 %, 2 ГБ, корзина 14 дней, буфер 30 с),
  правила категорий и Ignore-шаблоны (`.tmp`, `.crdownload`, `.part`, `Thumbs.db`, `desktop.ini`, `.nomedia`,
  `.thumbnails`, `Android/data`, `Android/obb`, `.lansync_trash` и др.).
- `lib/core/crypto/crypto_service.dart`: ключевая пара устройства Ed25519 + X25519 (seed 32 байта в
  `flutter_secure_storage`), `deviceId = SHA-256(Ed25519 pub)[0..16]`; подпись/проверка Ed25519; общий секрет
  X25519 и сессионный ключ HKDF-SHA256 из эфемерного и статического DH; AES-256-GCM для сообщений и чанков
  (nonce || ciphertext || mac, AAD с индексом чанка); PIN — Argon2id (19 МБ, 2 итерации, 32 байта) или
  PBKDF2-HMAC-SHA256; счётчик неверных попыток с экспоненциальной задержкой (30 с × 2^n после 5-й ошибки,
  максимум 1 час); Recovery Key — 25 слов (24 байта энтропии + контрольное слово, список 256 слов), PBKDF2
  обёртка мастер-ключа Vault; потоковый SHA-256 файла порциями по 64 КБ.

### Этап 2 — сеть, обнаружение, сопряжение и защищённый транспорт

- `lib/network/discovery/discovery_service.dart`: публикация `_lansync._tcp` с TXT `deviceId`, `deviceName`,
  `platform`, `port`; поиск и resolve mDNS; захват/освобождение `MulticastLock` на Android; fallback по
  `PairedDevices.lastIp` при блокировке multicast (AP Isolation); ручные точки по IP/порту; проверка текущей
  Wi-Fi сети по `TrustedNetworks` при включённом режиме доверенных сетей.
- `lib/network/pairing/pairing_service.dart`: ПК создаёт QR (JSON: token, 6-значный код, IP, порт, deviceId,
  name, platform, Ed25519/X25519 public keys, expiresAt) на 2 минуты; телефон сканирует QR (или вводит код +
  IP/порт), стороны обмениваются подписанными challenge-response сообщениями (`pair_request` →
  `pair_challenge` → `pair_confirm` → `pair_ok`) и сохраняют ключи в `PairedDevices` на обеих сторонах (TOFU).
- `lib/network/transport/`: сервер shelf + WebSocket на порту 48720 (`/ws` — E2EE, `/pair` — сопряжение);
  рукопожатие: проверка `deviceId` по `PairedDevices`, эфемерные X25519-ключи, подписи Ed25519, привязка к
  nonce клиента, вывод AES-256-GCM сессии; RPC и события; `TokenBucketRateLimiter`; потоковая передача
  чанками 2 МБ с шифрованием каждого чанка, докачкой `.part` с offset, проверкой SHA-256 и атомарным
  переименованием; прогресс для UI; тип зашифрованных сообщений `clipboard_push` для LAN Clipboard.
- `lib/network/diagnostics/network_diagnostics_service.dart`: Wi-Fi, доверенная сеть, статус MulticastLock,
  доступность TCP 48720 (loopback-проверка/пробный bind), наличие сопряжённых устройств и подсказки про
  брандмауэр Windows/роутер.

### Этап 3 — классификатор, индексатор, движок синхронизации

- `lib/core/utils/path_sanitizer.dart`: замена `: ? * " < > |`, обрезка завершающих точек/пробелов, защита
  зарезервированных имён Windows, укорачивание путей > 260 символов с сохранением расширения и хеш-суффиксом,
  префикс `\\?\` для длинных путей, генерация имён `.conflict_[Device]_[YYYYMMDD_HHMMSS]`.
- `lib/sync/scanner/file_scanner.dart`: категории `photos`, `screenshots`, `videos`, `documents`, `custom`;
  строгое разделение фото/скриншотов (папки `Screenshots`, имена `Screenshot_*`, а также раскладка
  `[Root]/[Category]/…` и `…/LAN Sync/<category>/…`); Ignore-фильтр (`.tmp`, `.crdownload`, `.part`,
  `Thumbs.db`, `desktop.ini`, `.nomedia`-каталоги, миниатюры мессенджеров, системные кэши); режимы
  «По умолчанию (Всё)» / «Выборочно»; инкрементальное обновление `FileIndex` (SHA-256 не пересчитывается при
  неизменных размере и mtime); повторные попытки до 5 раз с паузой 500 мс при занятом файле; мониторинг
  `Directory.watch(recursive: true)` с дебаунсом.
- `lib/sync/engine/sync_engine.dart`: обмен манифестами по активным категориям; соблюдение направлений
  `phoneToPc`, `pcToPhone`, `bidirectional`; пауза при заряде ниже порога (20 %) и опция «Видео только на
  зарядке» (`battery_plus`); проверка свободного места (порог 2 ГБ) перед приёмом каждого файла; раскладка на
  ПК `[КорневаяПапка]/[Категория]/[ГГГГ]/[ММ]/имя_файла` с отключением по датам; дедупликация по SHA-256;
  локальная корзина `.lansync_trash` с автоочисткой 14/30 дней; разрешение конфликтов копией
  `имя.conflict_[DeviceName]_[YYYYMMDD_HHMMSS].ext`; методы `syncNow()`, `pause()`, `resume()`; поток
  состояния для UI; ручное подключение по IP; обработка Share Intent.
- `lib/sync/cleaner/storage_cleaner_service.dart`: поиск фото/видео старше N дней, пересчёт локального
  SHA-256, сверка с активным манифестом ПК, расчёт освобождаемого объёма, удаление только после явного
  подтверждения (и повторной проверки SHA-256); удалённые записи убираются из индекса без tombstone, чтобы не
  удалить подтверждённую копию на ПК.

### Этап 4 — биометрия/PIN, контакты и Vault

- `lib/core/auth/auth_service.dart` и `lib/ui/auth/lock_screen.dart`: `local_auth` (BiometricPrompt / Windows
  Hello), резервный PIN (Argon2id-хеш, экспоненциальная задержка после 5 ошибок), автоблокировка 0/1/5 минут
  по жизненному циклу, `FLAG_SECURE` через счётчик причин (`lock` — экран блокировки, `vault` — раздел
  «Пароли»), повторная проверка личности перед «Паролями» и экспортом.
- `lib/vault/contacts/contacts_sync_service.dart`: `flutter_contacts` на Android (чтение/создание/обновление/
  удаление), vCard 3.0 + JSON-метаданные (`X-LANSYNC-ID`, `X-LANSYNC-UPDATED`), на Windows — БД и
  автообновление `[КорневаяПапка]/Contacts/contacts_backup.vcf`, отдельных карточек и
  `contacts_metadata.json`; двустороннее детерминированное слияние по ID/телефону/email без дубликатов
  (побеждает свежий `updatedAt`, побеждённый дубликат становится tombstone).
- `lib/vault/passwords/password_vault_service.dart`: мастер-ключ 32 байта в защищённом хранилище ОС,
  AES-256-GCM для паролей (AAD = id записи), мастер создания Vault и подтверждения Recovery Key, слияние
  записей по id/updatedAt (tombstone при равенстве), импорт/экспорт CSV Chrome/Edge (`name,url,username,
password,note`), экспорт/импорт `.lsyncvault` (обёртка мастер-ключа Recovery Key + зашифрованные записи),
  восстановление по Recovery Key, копирование с таймером автоочистки буфера 30 с, синхронизация Vault между
  устройствами по E2EE-каналу с перешифровкой при смене мастер-ключа.

### Этап 5 — фоновая работа, трей, UI и брандмауэр

- `lib/sync/background/android_background_service.dart`: `flutter_foreground_task` с `serviceTypes:
[ForegroundServiceTypes.dataSync]`, постоянное уведомление, тики для автосинхронизации, `receive_sharing_intent`
  (мгновенная внеочередная отправка файлов/медиа/текста), мастер запроса разрешений.
- `lib/sync/clipboard/lan_clipboard_service.dart`: отправка/приём текста и ссылок по E2EE-каналу, история,
  авторежим приёма, автоочистка локального буфера через настраиваемый интервал.
- `lib/sync/background/windows_tray_service.dart` + `scripts/setup_windows_firewall.ps1`: сворачивание в трей при
  закрытии окна, меню «Открыть», «Синхронизировать сейчас», «Пауза / Возобновить», «Выход», автозапуск
  (`launch_at_startup`), скрипт брандмауэра для TCP 48720 и UDP 5353 только в профиле Private (+ `-Remove`).
- `lib/ui/…`: адаптивный Material 3 (`NavigationRail` на Windows, `NavigationBar` на Android): Дашборд
  (статус, очередь, прогресс, скорость, LAN Clipboard, индикаторы лимитов/пауз, «Освободить место на
  телефоне»), Категории и папки (режим, направления, добавление папок, Ignore-редактор, пороги батареи/диска,
  лимит скорости, корзина, автоочистка буфера, автоблокировка), Пароли и контакты, Устройства и безопасность
  (QR генерация на ПК, сканер на Android, код, ручной IP, доверенные сети, биометрия/PIN, Recovery Key,
  мастер разрешений, диагностика сети, автозапуск), Журнал (фильтры по категориям и статусам).
- `lib/main.dart` — полная связка инициализации БД, сервисов, сервера, mDNS, автосинхронизации, фоновых служб
  и `ProviderScope`.

## Дополнительные фичи (сверх ТЗ)

- **Генератор паролей и аудит надёжности Vault.** В диалоге добавления/редактирования пароля — генератор на `Random.secure`
  (длина 12–64, наборы `A-Z`, `a-z`, `0-9`, символы, исключение похожих `i l 1 L o 0 O`, гарантированный символ из
  каждого набора, энтропия в битах) и пятисегментный индикатор стойкости с подсказкой. В разделе «Пароли» карточка
  «Аудит надёжности Vault» показывает оценку, количество коротких/пустых (<12 символов) и повторяющихся паролей
  (`PasswordVaultService.analyzeHealth()`, открытые пароли не логируются и не покидают память).
- **Корзина версий `.lansync_trash`: просмотр и восстановление.** На ПК перезаписанные и удалённые файлы сохраняются
  в `.lansync_trash/<timestamp>/<исходный относительный путь>`, поэтому любую версию можно вернуть на прежнее место
  (при занятом пути создаётся `.conflict_Restored_[время]`). В «Категории и папки» → «Открыть корзину версий» —
  список файлов с датой, размером и кнопкой «Вернуть»; старые пакеты по-прежнему автоочищаются по сроку хранения.
- **Поиск дубликатов файлов по SHA-256.** На дашборде кнопка «Найти дубликаты» группирует активные записи `FileIndex`
  по контрольной сумме и показывает отчёт: группы, число лишних копий, потенциально освобождаемый объём и пути
  файлов. Файлы автоматически не удаляются — решение остаётся за пользователем.

## Доработки после аудита (v1.1.1)

- **Выбор папок на Android:** нативный `ACTION_OPEN_DOCUMENT_TREE` (`MainActivity.pickDirectory`) с преобразованием
  SAF document tree в реальный путь файловой системы (`/storage/emulated/0/...`, поддержка SD-томов `/storage/<volume>`);
  на Windows по-прежнему используется `file_picker` (`file://` URI → путь).
- **Произвольные папки:** для каждого добавленного правила в UI доступны собственные направление
  (`phoneToPc` / `pcToPhone` / `bidirectional`) и переключатель «Синхронизировать удаления»; движок применяет удаления,
  если они включены хотя бы у одного принимающего правила категории, а целевой путь выбирает по правилу с заданной
  подпапкой назначения (`targetSubpath`).
- **Vault — авторезервная копия на ПК:** при создании/изменении Vault, импорте CSV, восстановлении из `.lsyncvault` и
  синхронизации Vault с телефоном на ПК автоматически обновляется `[КорневаяПапка]/Vault/lan_sync_backup.lsyncvault`
  (атомарная запись через `.tmp`, сериализация через очередь, статус и время обновления показываются в разделе «Пароли»).
- **Системные уведомления Android:** при паузе синхронизации из-за низкого заряда батареи или нехватки места на диске
  показывается отдельное уведомление высокого приоритета (канал «LAN Sync — важные события») с защитой от спама
  (не чаще раза в 10 минут для одной и той же причины); текст постоянного foreground-уведомления также показывает причину.
  Ранняя проверка батареи выполняется до сканирования и подключения к сети.
- **Интеграционные тесты (`test/integration_test.dart`):** реальный loopback WebSocket — рукопожатие X25519/Ed25519,
  RPC в AES-256-GCM сессии, потоковая передача чанков с докачкой `.part`, синхронизация Vault с разными мастер-ключами
  и авторезервной копией; сквозная синхронизация двумя `SyncEngine` (телефон → ПК) с проверкой раскладки
  `[Категория]/[ГГГГ]/[ММ]`, `FileIndex` и журнала.

## Доработки v1.2.0 (максимальная полировка и платформы)

- **Android 15:** `autoRunOnBoot`/`autoRunOnMyPackageReplaced` отключены (запрет `BOOT_COMPLETED` → `dataSync` в API 35),
  плагин обрабатывает `Service.onTimeout` (лимит 6 ч/24 ч), а возврат приложения в foreground перезапускает foreground-службу
  и сбрасывает таймер.
- **Windows:** единый экземпляр приложения (named mutex + фокус существующего окна), toast-уведомления в центре уведомлений
  (WinRT через PowerShell), автозапуск `--autostart` стартует скрыто в трее (без окна и кнопки на панели задач),
  горячие клавиши `Ctrl+R` (синхронизировать), `Ctrl+P` (пауза/возобновить), `Ctrl+L` (заблокировать).
- **Мгновенная синхронизация:** `AutoSyncCoordinator` подписан на `FileScanner.watch()` (`Directory.watch` + дебаунс):
  изменения файлов сразу запускают автосинхронизацию (плюс периодический таймер и тики foreground-службы).
- **Контакты:** импорт `.vcf` через файловый пикер (Android и Windows) и восстановление из
  `[КорневаяПапка]/Contacts/contacts_backup.vcf` одной кнопкой с объединением без дубликатов и записью в адресную книгу.
- **Очистка телефона:** выбор срока 30/60/90 дней и предпросмотр списка файлов, подтверждённых на ПК по SHA-256,
  перед удалением. Восстановление файла из `.lansync_trash` сразу запускает повторную синхронизацию.
- **Оформление:** новый фирменный значок приложения (бирюзовый щит с синхронизацией и замком) для Android (все mipmap),
  Windows EXE и трея; онбординг первого запуска (3 шага: сопряжение, папки, безопасность); ограничение ширины контента
  на широких экранах Windows (max-width 1240) и горячие клавиши.

## Доработки v1.3.0 (все оставшиеся направления)

- **Vault 2.0:** категории, теги, избранное и фильтры записей; история изменений паролей (последние 20 значений
  на запись, шифруются AES-256-GCM); повторное подтверждение личности (re-auth) перед открытием/редактированием,
  копированием пароля, просмотром истории и экспортом; история и TOTP входят в `.lsyncvault` и синхронизируются
  между устройствами с перешифровкой при смене мастер-ключа.
- **TOTP-аутентификатор:** RFC 6238 (HMAC-SHA1, 6 цифр, 30 с), вкладка «TOTP» с живыми кодами и прогрессом периода,
  добавление вручную и импорт ссылок `otpauth://totp/...`, копирование кода с автоочисткой буфера; секреты шифруются
  мастер-ключом Vault (`lansync-totp-v1|id`), синхронизируются и восстанавливаются из `.lsyncvault`.
- **LAN-чат:** экран «Чат» (6-я вкладка), история сообщений в Drift, доставка по E2EE-каналу (`chat_push`),
  системные уведомления о входящих сообщениях на Windows/Android, очистка истории.
- **Зеркалирование уведомлений Android → ПК:** `NotificationListenerService` + EventChannel
  `lan_sync/notifications`, RPC `notification_push`; входящие уведомления показываются toast-ом в центре уведомлений
  Windows; переключатель и кнопка выдачи доступа в «Устройства и безопасность».
- **Удалённый проводник:** просмотр файлов сопряжённого устройства (`remote_list`) с поиском и фильтром категорий и
  скачивание выбранных файлов по требованию с докачкой (`file_pull`) в `Загрузки/LAN Sync Remote/<устройство>/`.
- **Multi-device:** `SyncEngine.syncAllPeers()` синхронизирует все обнаруженные сопряжённые устройства за один проход;
  кнопка синхронизации у каждого устройства в списке сопряжённых; автосинхронизация и трей используют multi-device.
- **Wi-Fi Direct (Android):** нативный `WifiP2pManager` (поиск, подключение WPS PBC, состояние группы и IP владельца)
  с экраном в «Устройства и безопасность» для работы без роутера.
- **Локализация RU/EN:** выбор языка интерфейса (системный/русский/English), `GlobalMaterialLocalizations`,
  словарь `lib/l10n/translations_en.dart` и локализованный UI-кит `lib/ui/l10n_ui.dart`; выбор темы
  (системная/светлая/тёмная) и 5 акцентных палитр, сохраняемые в БД.
- **Диагностика:** экспорт отчёта (диагностика сети + журнал без секретов) в файл из экрана «Журнал».
- **Обновления:** per-ABI APK в манифесте (arm64/arm/x64 выбираются по `Abi.current()`, fallback — universal),
  докачка обновлений через HTTP Range, **установщик Windows** `lan-sync-setup-x64.exe` (Inno Setup, установка в
  `%LOCALAPPDATA%\Programs\LAN Sync`, где работает самообновление) и опциональная подпись кода Authenticode
  (секреты `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD`).
- **Тесты:** добавлены проверки TOTP по векторам RFC 6238, локализации, а интеграционный loopback-тест расширен
  синхронизацией TOTP, категорий/тегов/избранного и истории паролей.

## Доработки v1.4.0 (autofill, расширенный Vault, центр передач, MSIX)

- **Android AutofillService:** `LanAutofillService` + кэш `LanAutofillStore` в памяти процесса; LAN Sync предлагает
  логины/пароли Vault в полях входа других приложений и браузеров. Включается в «Устройства и безопасность» →
  «Автозаполнение Android (Autofill)» с re-auth; кэш расшифрованных записей очищается при блокировке приложения,
  выключении функции и завершении работы.
- **Vault:** TOTP теперь поддерживает HMAC-SHA1/SHA256/SHA512, 6 или 8 цифр, периоды 15/30/60 с (поля хранятся в БД
  и синхронизируются), экспорт QR-кода `otpauth://` для переноса в другие аутентификаторы; история паролей
  синхронизируется между устройствами и входит в `.lsyncvault`; восстановление `.lsyncvault` умеет **объединять**
  локальные данные с файлом (merge) или заменять их; проверка утечек **Have I Been Pwned** по k-anonymity
  (только 5 символов SHA-1-хеша, без раскрытия паролей) с отчётом по записям.
- **Контакты:** vCard 3.0 и синхронизация расширены полями «Адрес», «День рождения», «Сайт», «Группы»;
  редактор контактов и карточка списка показывают новые поля, импорт `.vcf` их сохраняет.
- **Центр передач:** очередь/история файлов с прогрессом, скоростью и статусами (активные, завершённые, ошибки,
  отменённые), карточка на дашборде и полноэкранный диалог; отмена текущей синхронизации с сохранением `.part`
  для докачки и повтор синхронизации. Передачи удалённого проводника также попадают в центр.
- **Политика конфликтов:** выбор в настройках — сохранять обе копии (конфликтный файл), оставлять локальную версию
  или заменять удалённой (локальная копия на ПК уходит в `.lansync_trash`).
- **Расписание/тихие часы:** автосинхронизация (таймер, watcher, фоновая служба) не запускается в заданном интервале
  (поддерживается переход через полночь), ручная синхронизация продолжает работать.
- **Multi-device:** подключения ко всем сопряжённым устройствам устанавливаются параллельно, затем выполняется
  синхронизация по каждому доступному пиру.
- **Android 15:** явный edge-to-edge режим и `SafeArea` в оболочке; обработка `onTimeout` dataSync-службы с системным
  уведомлением о лимите 6 ч/24 ч. **Windows:** AppUserModelID `LANSync.App` в ярлыках установщика, процессе и
  toast-уведомлениях; **MSIX**-пакет `lan-sync-windows-x64.msix` собирается в release workflow (подписывается при
  наличии сертификата) вместе с Inno Setup установщиком.
- **Wi-Fi Direct:** после создания P2P-группы кнопка «Подключиться по IP владельца» подставляет IP владельца группы
  и добавляет ручную точку подключения для сопряжения/синхронизации без роутера.
- **Тесты:** widget-тесты локализации/UI, проверки TOTP SHA256/SHA512 и QR-ссылок, HIBP-парсера, расширенного vCard,
  фаззинг `PathSanitizer` и CSV, интеграционная проверка синхронизации TOTP-параметров и истории паролей.

## Доработки v1.5.0 (push-загрузка на устройство, фильтр уведомлений, локализация полей, системные контакты)

- **Удалённый проводник — загрузка файлов на устройство:** новый push-протокол `remote_upload_begin` /
  `remote_upload_finish` / `remote_upload_abort` (`FilePushReceiver`): файл передаётся по E2EE-каналу в целевую папку
  категории удалённого устройства с проверкой размера и SHA-256, разрешением конфликтов имён, индексацией и записью
  в журнал. Кнопка «Загрузить на устройство» в диалоге проводника с прогрессом и скоростью; передачи отображаются
  в центре передач. Загрузка также поддержана интеграционным loopback-тестом.
- **Фильтр зеркалирования уведомлений:** поле «Игнорировать приложения» в настройках (пакеты, названия или префиксы
  вида `com.google.*`), сохраняется в БД и применяется до отправки уведомления на ПК.
- **Локализация:** подписи полей ввода, hint’ы, helper’ы и tooltip’ы переведены на локализованный `context.tr(...)`;
  словарь английского языка расширен для всех статических строк UI, включая новые экраны.
- **Системные контакты Android:** `FlutterContactsGateway` теперь читает и записывает адрес, день рождения и сайт
  (в дополнение к имени, телефонам, email, организации и заметкам), синхронизируя их с БД, vCard и ПК.
- **Тесты:** прежние 42 теста + интеграционная проверка push-загрузки файла с телефона на ПК и записи в индекс.

## Доработки v1.6.0 (вложения и офлайн-очередь чата, фото контактов)

- **LAN-чат 2.0:** офлайн-очередь сообщений (`status: pending/sent/failed`) с автоматической отправкой при появлении
  защищённого соединения и кнопкой «Повторить» у сообщения; статусы «В очереди» / «Ошибка отправки» в пузыре.
- **Вложения в чате:** кнопка «Прикрепить файл», передача по push-протоколу
  `chat_attachment_begin` / `chat_attachment_finish` / `chat_attachment_abort` с проверкой размера и SHA-256,
  сохранением в `ApplicationSupport/chat_attachments/<устройство>/<id сообщения>/`, привязкой пути к сообщению и
  отображением имени/размера/пути вложения в пузыре. Вложения также поддерживают офлайн-очередь и учитываются в центре
  передач. Подпись к тексту сообщения отправляется вместе с вложением.
- **Контакты — фото:** поле `photoBase64` в БД и модели, кодирование/декодирование `PHOTO` в vCard 3.0, чтение и запись
  фото через `flutter_contacts` (`photoThumbnail`), выбор/удаление фото в редакторе (до 512 КБ) и отображение аватара
  в списке контактов.
- **Тесты:** добавлены интеграционные проверки LAN-чата (текст + вложение с телефона на ПК) и офлайн-очереди
  (текст/вложение со статусом `pending`), проверка PHOTO в vCard.

## Доработки v1.7.0 (бэкап настроек, лимит размера файлов, Проводник/CLI, счётчик чата)

- **Резервная копия настроек:** экспорт/импорт JSON (`SettingsBackupService`) параметров лимитов, правил категорий,
  Ignore-списка, доверенных Wi-Fi сетей и пользовательских KV-настроек (язык, тема, уведомления, чат, конфликты,
  тихие часы, лимит размера файла); пароли Vault, контакты и ключи в файл не попадают. Кнопки в «Устройства и
  безопасность» → «Резервная копия настроек» с подтверждением замены и перезагрузкой лимитов движка.
- **Лимит размера принимаемого файла:** настройка в МБ (0 — без лимита); движок пропускает слишком большие входящие
  файлы и показывает уведомление «Пропущено крупных файлов: N».
- **Контекстное меню Проводника и CLI:** `scripts/install_explorer_menu.ps1` добавляет пункт «Отправить в LAN Sync»
  для файлов (HKCU, без администратора); `lan_sync.exe --send <файл>` отправляет файл на сопряжённое устройство.
  Второй экземпляр процесса при уже запущенном приложении складывает пути в `pending_sends.txt` (native `main.cpp`),
  а работающий LAN Sync подхватывает очередь и отправляет файлы с системным уведомлением о результате.
- **Vault:** в истории паролей появилась кнопка «Восстановить этот пароль» (предыдущий пароль автоматически сохраняется
  в историю).
- **LAN-чат:** счётчик непрочитанных сообщений на иконке чата в навигации (Badge) со сбросом при открытии чата и
  обработкой входящих в реальном времени; уведомления о вложениях содержат имя файла.
- **Тесты:** добавлен интеграционный тест экспорта/импорта резервной копии настроек (правила, Ignore, сети, KV).

## Доработки v1.8.0 (предпросмотр в проводнике, фильтр важных уведомлений, доступность)

- **Предпросмотр файлов в удалённом проводнике:** кнопка «Предпросмотр» для изображений и текстовых файлов
  (txt/md/json/csv/log/xml/yaml/ini/conf/dart) — файл по требованию скачивается во временную папку
  `fetchRemoteFileToTemp` (с проверкой SHA-256) и открывается в диалоге (изображение или моноширинный текст до 200 КБ);
  «Загрузки» не засоряются. Добавлена интеграционная проверка `browseRemoteFiles` + `fetchRemoteFileToTemp`.
- **Фильтр «только важные уведомления»:** переключатель в настройках зеркалирования Android; нативный
  `NotificationListenerService` пропускает только уведомления высокого приоритета, сообщений, звонков, будильников,
  напоминаний и событий; настройка хранится в БД, входит в резервную копию настроек и применяется при старте.
- **Доступность:** `Semantics`-метки с полным текстом оценки для индикатора стойкости пароля и строк центра передач
  (файл, устройство, категория, объём, скорость, статус) с исключением дублирующего чтения внутренних виджетов.
- **Тесты:** расширен loopback-интеграционный тест (предпросмотр файла через удалённый проводник).

## Доработки v1.9.0 (превью изображений в чате, статус в трее, заголовок окна)

- **LAN-чат:** изображения-вложения (jpg/jpeg/png/gif/webp/bmp) с доступным локальным файлом показываются
  миниатюрой (до 260×190, `cacheWidth: 520`) прямо в пузыре сообщения; для остальных файлов остаётся карточка
  с именем, размером и путём.
- **Windows:** всплывающая подсказка иконки трея динамически обновляется статусом движка
  («Синхронизация… · Устройство», «Пауза», «Ожидание зарядки» и т.д.) через `setStatusText`; заголовок главного окна
  изменён с `lan_sync` на `LAN Sync`.
- **Стабильность:** все изменения проходят `flutter analyze`, 44 теста и полные CI-сборки Android/Windows.

## LAN Sync v8.0.0 (02.01.2027): OmniCore IPC-мост (Contract Freeze v1.0), Android-сборка lansync_native и физический E2E Android 16

- **OmniCore IPC (L1–L3):** `packages/omnicore_sdk/lib/src/omnicore_contract_v1.dart` —
  проводной контракт `OmniCoreHostService` (named pipe `\\.\pipe\OmniCoreHost_v1`,
  4-байтная big-endian длина + JSON-RPC 2.0, лимит 16 МиБ): маппинг манифеста
  LAN Sync (`crypto_namespace = omnicore-mod-lansync`, privacy 3→4, слоты →
  `VramPriority`), парсеры heartbeat/lease/status/fingerprint/panic receipt,
  мапперы событий и потоковый декодер кадров; `lib/v2/omnicore/omnicore_ipc_client.dart`
  (корреляция по `id`, уведомления, таймауты, переподключение), Windows
  FFI-транспорт `omnicore_windows_pipe.dart` (`CreateFileW` + `PeekNamedPipe`-опрос +
  `WriteFile`), адаптеры `ipc_hosts.dart` (`CoreHost`/`VramOrchestrator` + честные
  `OmniCoreHostUnavailable` для отсутствующих методов), `OmniCoreModeResolver`
  (Standalone — основной режим, `omnicore_host` — только при всех 8 хостах) и
  карточка «Интеграция с OmniCore» в разделе «Система»; `tool/omnicore_probe.dart`,
  `docs/OMNICORE_INTEGRATION.md`, golden-фикстуры реального хоста и живой
  интеграционный тест с `OmniCoreHostService`.
- **Android-сборка lansync_native (N1):** `scripts/build_android_native.sh` собирает
  крейт под ARM64/ARMv7/x86_64 (NDK), CI (`build.yml`/`release.yml`) кладёт
  `liblansync_native.so` в `jniLibs` APK; `NativeDonorBridge` загружает библиотеку
  по имени на Android; `arboard`/`self-replace` — только десктоп (на Android —
  платформенные каналы).
- **Надёжность телеметрии:** на Windows `lansync_native` больше не вызывает
  зависающие `sysinfo::Disks`/`refresh_processes`: диски — `GetDiskFreeSpaceExW`
  с таймаутом 200 мс на том и запоминанием зависших корней, процессы — Toolhelp.
- **Физический E2E (Android 16, CPH2725):** установка/обновление `adb install -r`,
  онбординг и мастер настройки, создание PIN (Argon2id), дашборд, блокировка/вход
  по PIN, раздел «Система» с карточкой OmniCore, APK содержит
  `lib/arm64-v8a/liblansync_native.so` (см. `docs/E2E_CHECKLIST.md`).
- **Проверки v8.0.0:** `flutter analyze --no-pub` — 0 issues; CI `Analyze & tests` —
  **1835 passed, 7 skipped, 0 failed**; покрытие **84.6%** исходный код
  (72732/85978) и **90.0%** бизнес-логика (47676/52959), гейт `--min 90 --min-overall 80`;
  Rust: `cargo test --workspace` (10 крейтов, включая 7 тестов `lansync-native`),
  clippy/fmt; живой OmniCore-тест (Windows).
- **Остаётся (честно):** L4-сопряжение (после IPC-методов OmniCore), N2–N8
  (grammers/QUIC/ort/FFI-расширение/ПК-служба/ПРО-адаптеры/Android-фон), U1–U6
  редизайн экранов, F1–F10, покрытие 90/95, внешние блокеры — по плану
  `docs/PLAN.md`.

## LAN Sync v7.0.0 (01.01.2027): нативные донорские Rust-крейты и FFI-мост

- **Реально использованы доноры с GitHub (не только документация):** добавлен
  Rust-крейт `rust/crates/lansync_native` (cdylib), который компилирует
  исходники донорских крейтов `arboard 3.7.0` (1Password/arboard —
  системный буфер обмена), `sysinfo 0.30.13` (GuillaumeGomez/sysinfo —
  реальная телеметрия CPU/RAM/дисков/процессов), `notify 6.1.1`
  (notify-rs/notify — горячие папки, реальные события ФС) и
  `self-replace 1.5.1` (mitsuhiko/self-replace — атомарная замена
  бинарника). Cargo.lock фиксирует версии и хеши; исходники не
  переписывались. Лицензии и источники — в `docs/DONORS.md` (раздел 6.1).
- **FFI-мост во Flutter:** `lib/v2/native/native_donor_bridge.dart` на
  `dart:ffi` загружает `lansync_native.dll`/`liblansync_native.so`, читает
  версию, JSON-телеметрию (`lansync_native_telemetry_json`), буфер обмена
  (`lansync_native_clipboard_read/write`); при отсутствии библиотеки
  возвращает `null` без имитации. `DonorFeatureService` получил
  `nativeDonors`, `nativeDonorVersion`, `nativeTelemetry()`,
  `nativeClipboardRead/Write`. Тесты: `cargo test -p lansync-native` (7,
  включая реальные `notify`-события) и `test/v7_native_donor_bridge_test.dart`
  (реальная загрузка DLL).
- **Сборка/упаковка:** CI-job `Analyze & tests` собирает
  `cargo build --release -p lansync-native` до unit-тестов; `Windows x64` и
  `Release` собирают библиотеку и кладут `lansync_native.dll` рядом с
  `lan_sync.exe` (ZIP/установщик/MSIX). Добавлена зависимость `ffi ^2.1.0`.
- **Проверки v7.0.0:** `flutter analyze --no-pub` — 0 issues; CI `Analyze &
tests` — полный набор тестов и покрытие (гейт `--min 90 --min-overall 80`);
  Rust `cargo test --workspace`/`clippy`/`fmt`; релиз `v7.0.0` с 8 ассетами.
- **Честные ограничения:** остальные тяжёлые донорские/платформенные слои
  (grammers MTProto, ort DirectML/CUDA, iroh/QUIC, WASAPI/NVENC/whisper/Piper,
  Windows Session 0, Android NDK-сборка `lansync_native`) остаются
  адаптерами/внешними блокерами; ручная приёмка на устройствах — в
  `docs/E2E_CHECKLIST.md`.

## LAN Sync v6.0.0 (31.12.2026): полный редизайн, донорские фичи, нативные MediaStore-мосты и покрытие 80/90

- **Редизайн UI/UX:** расширенные дизайн-токены `LanSyncThemeTokens`
  (spacing/elevation/motion/typography/surface/hero-gradient), современные
  компонентные темы Material 3 (Card/Dialog/Input/Button/Chip/Navigation/
  SnackBar/PopupMenu/DatePicker/TimePicker/Switch/Checkbox/Radio/Slider),
  новый адаптивный `AppShell` (кастомный sidebar 88/264 dp с бренд-блоком,
  pill-индикатором и поиском; мобильный AppBar/NavigationBar), обновлённые
  бренд-маркер, `QuickActionTile`, `ExpressiveSurface`/`ExpressiveSectionTitle`,
  `SyncGauge`, скелетоны; hero-дашборд с градиентным статус-блоком,
  метриками и современной сеткой быстрых действий; редизайн V2-хаба
  (`V2HeroCard`, `V2ActionTile`, `V2MetricTile`, плавные переходы с reduce
  motion, Semantics, 320dp–4K). Документ — `docs/DESIGN_SYSTEM.md`.
- **Доноры реально в продукте:** `DonorFeatureService` + раздел «Доноры» в
  V2-хабе — умные альбомы Immich-style (годы/месяцы/типы/избранное/гео/
  синхронизация), инсайты и health медиатеки, здоровье сопряжённых устройств
  (Syncthing/KDE Connect-style), библиотека шаблонов промптов (Open WebUI/
  LibreChat/Jan-style) с переходом в AI-помощник, Nearby/быстрые действия
  LocalSend-style, матрица донор→фича→статус (`docs/DONOR_INTEGRATION.md`).
  В Offline-галерее — поиск по метаданным/OCR и фильтр по умным альбомам;
  в AI-помощнике — чипы шаблонов; в Telegram/ПРО — карточки метрик/бейджи.
- **Системные остатки v2.0/v4.0:** новый раздел «Система» — динамическая
  launcher-иконка Android `classic/teal/dark` (`activity-alias`) с
  подтверждением и обработкой ошибок; OEM-фон (JobScheduler 15–1440 мин,
  charging/unmetered, статус, отмена, подсказки по бренду, автозапуск/
  батарея/exemption); статус FGS звонка; загрузка локальных моделей по
  пользовательскому URL (`HttpModelDownloader`, прогресс/отмена/валидация,
  KV `v2_local_model_urls_v1`), проверка Ollama/LM Studio. Нативный Android
  MediaStore-мост `MediaV2Bridge.kt` + `MediaV2JobService.kt` (каналы
  `lan_sync/media_v2`, `/events`: permissions/partial access Android 14+,
  cursor-запрос MediaStore.Images/Video, потоковое чтение с лимитом,
  ContentObserver, JobScheduler) зарегистрирован в `MainActivity`/манифесте.
- **Качество и покрытие:** расширены тесты (новые `test/v6_*`): покрытие
  поднято до цели ТЗ v2.0 — **84.7%** исходного кода без `*.g.dart`
  (72228/85248), **90.3%** бизнес-логики (47220/52285); CI-гейт
  `--min 90 --min-overall 80`. Полный прогон в CI:
  **1755 passed, 4 skipped, 0 failed**. `flutter analyze --no-pub` — 0 issues,
  `l10n_scan` — 0 замечаний (ru/en/de/es), `secret_scan`/`dependency_audit`/
  `osv_audit`/SBOM — OK; Rust — 283 теста, clippy/fmt зелёные.
- **Документация:** `docs/DESIGN_SYSTEM.md`, `docs/DONOR_INTEGRATION.md`,
  обновлены `docs/PLAN.md`, `docs/DONORS.md`, `docs/THREAT_MODEL.md`,
  `docs/E2E_CHECKLIST.md`, `docs/DEV_SETUP.md`, README.
- **Честные ограничения v6.0.0:** реальные grammers MTProto, flutter_rust_bridge/
  cargokit, ort DirectML/CUDA, iroh/QUIC, WASAPI/NVENC/whisper/Piper/WinRT,
  Windows Session 0/ITaskService и физическая приёмка остаются внешними
  слоями/блокерами; Android MediaStore-мост проверяется сборкой/CI и требует
  ручного прогона на устройстве; лицензии доноров требуют повторной сверки
  перед публикацией.

## LAN Sync v2.0 (30.12.2026, версия 5.0.0+34): личное облако, Offline-First кэш, питание ПК, E2EE Telegram-мост, гибридный AI и Экосистема ПРО

- **Нативное ядро Rust 2021** (`rust/`, 9 крейтов: `lansync_core`, `lansync_storage`,
  `lansync_net`, `lansync_power`, `lansync_tg`, `lansync_vision`, `lansync_ai`,
  `lansync_agent`, `lansync_pro`): BLAKE3/FastCDC 512 КиБ/2 МиБ/8 МиБ/zstd,
  int8 и Packed2 128/192-байтные векторы, `.sync-tmp` → BLAKE3 → atomic rename
  `/YYYY/MM/DD/hash.ext`/`.conflict-copy`/resume, TLS pinning, WoL, токен-бакет,
  расписания и guard'ы питания, BIP-39/HKDF/ChaCha20-Poly1305/anti-replay/квоты,
  DBSCAN/NMS/качество/дедуп, Privacy Gate/AI-router/SSE, агент и 7 модулей ПРО;
  **283 Rust-теста**, `cargo clippy -D warnings`, `cargo fmt --check`. Тяжёлые
  адаптеры (grammers/rustls, axum/quinn/iroh/mdns-sd, ort DirectML/CUDA,
  xcap/UIA/enigo, WASAPI/whisper/Piper/openWakeWord, NVENC/MF, Session 0
  service) вынесены в следующий нативный слой — см. `docs/ADR-002-lansync-v2-native-core.md`.
- **OmniCore Module SDK + Standalone** (`packages/omnicore_sdk`): `ModuleManifest`
  `module_id=lansync`, `crypto_namespace=lansync`, 5 Telegram-топиков,
  `privacy_default` (`STRICT_LOCAL` для «Документы/Личное/Семья»,
  `SANITIZED_CLOUD` для обычных фото), `ai_slot_request P2_BACKGROUND` с
  уступкой VRAM при KVM/голосовом агенте; `OmniCoreModuleAdapter` (гарды против
  второй Session 0/эксклюзивного захвата) и `StandaloneModuleHost`.
- **Данные:** Drift schema **v12** (миграция v11→v12 идемпотентна, старые данные
  и протоколы v4.0 сохранены): `media_assets`, `vec_clip_embeddings`,
  `face_clusters`, `face_detections`, `ai_providers`, `ai_asset_annotations`,
  `ai_chat_sessions`, `ai_chat_messages`, `power_schedules`, `sync_queue_tg`,
  `privacy_audit_entries`; индексы/каскады; `KvKeys` и переносимые ключи без
  секретов (`SettingsBackupService`).
- **Offline-First медиатека:** `OfflineMediaRepository` (timeline/поиск/30k),
  `TieredStorageManager` (pinned/hot/cold, квоты 2/5/10/20 ГБ, порог 90%,
  вытеснение только при `synced_verified=true`, оценка ~660 МБ на 30k),
  `VectorIndexService`/`Int8VectorCodec` (512/768 dim, sqlite-vec детект +
  точный int8-fallback), `FaceClusteringService`, `MediaDerivativesService`
  (WebP 360px q75/q60, качество/хеши/дедуп, FFmpeg-контракт), `AndroidMediaCollector`
  (MediaStore/WorkManager/частичные права `READ_MEDIA_VISUAL_USER_SELECTED`),
  `TlsCertificatePinning`; Offline-галерея в UI.
- **Питание ПК:** `PowerScheduleEngine`/`PowerServiceController`/
  `OneClickPowerSetup` (cron/interval/one-time, 5–960 мин, `SMART_SYNC_WITH_CAP`
  grace 3 мин/активность до потолка, `FIXED_WINDOW`, `STAY_AWAKE`, S4/S0-S3/S5,
  `UserActivityGuard` 10 мин/60 с/+30 мин, `BatteryGuard` <20% → S4, профили
  Дом/Работа/Поездка); Windows-раннер: `powerGetStatus`, `powerGetLastInputMs`,
  `powerSetThreadExecutionState`, `powerGetPlatformRole`, `powerTransition`,
  `powerApplyWakeTimer`/`powerCancelWakeTimer`; `powercfg /hibernate on`/RTCWAKE
  в адаптере. Реальная служба Session 0/`ITaskService WakeToRun` — внешний слой.
- **E2EE Telegram-мост:** `TelegramBridgeService` + BIP-39 (2048), HKDF-SHA256
  `k_media/k_index/k_control/k_ai_vault`, ChaCha20-Poly1305 с AAD/padding,
  BLAKE3-целостность, anti-replay (±300 с, seq/nonce), FLOOD_WAIT/суточный лимит
  30 ГБ, 5 топиков, очередь `sync_queue_tg` с resume/retry, зашифрованная
  сессия/бэкап ключей (PBKDF2 ≥100k + AES-GCM), `NativeTelegramTransport`
  (контракт к Rust/grammers; без согласия сетевые вызовы запрещены).
- **AI и Privacy Gate:** `PrivacyGate` (`STRICT_LOCAL` блокирует облако/ботов;
  `SANITIZED_CLOUD` удаляет EXIF/GPS/XMP, ресайз 1024px, `[MASKED]` для
  паспорта/карт Luhn/телефона/email/СНИЛС/ИНН; `FULL_CLOUD` только consent +
  явное действие; аудит без секретов); `AiRouterEngine` (14 провайдеров,
  Gemini Flash/Flash-Lite/Gemma 4 по умолчанию, SSE/NDJSON-стриминг, fallback
  при 429/5xx/сети с сохранением истории, rate-limit, health/latency/tokens,
  ключи только в `SecretStore`, Ollama/LM Studio discovery, каталог/VRAM 6 ГБ/
  RAM 32 ГБ/NVMe, Telegram-бот адаптер с debounce 2.5 с); `AskGalleryService`
  («Спроси свою галерею», карточки/стриминг/сессии, локальный HashingTextEmbedder
  fallback), `DocRadarService`/`SnapVaultService`, `AutoCuratorService`,
  `VideoAnalysisService`.
- **Голосовой/экранный агент:** PTT-машина состояний, wake word/Silero VAD/
  whisper/sherpa/Piper/WinRT контракты, STT Groq/Gemini + fallback, xcap/UIA/
  Set-of-Mark/DPI, remote/local VLM, enigo `InputExecutor`, системные команды
  без shell, Kill-Switch (Esc×3/Ctrl+Shift+Esc/резкое движение), классификатор
  опасных действий и подтверждение голосом+окном (таймаут = отказ),
  `ScreenPrivacyGate` (чёрный список окон паролей/банков/DocRadar → только
  локальный VLM), удалённое управление Ed25519/anti-replay.
- **Экосистема ПРО (7 модулей):** `ScreenRecallService`, `MeetingScribeService`,
  `KvmService`, `ContinuityClipboardService`, `VisualRpaService`,
  `TripGuardService`/`HotFolderService`, `SelfUpdaterService`, фасад
  `ProModulesController` (KV без секретов, Panic Lock), `SmartCleanupService`;
  адаптеры Win32/Android/MethodChannel с честной обработкой отсутствия
  нативного слоя.
- **Остатки v4.0.0:** исправлены `_MediaPreviewDialog._initVideo` (синхронные
  ошибки/dispose + экран ошибки/«Повторить») и `_RouterTokenBucket.consume`
  (замороженные часы/лимит итераций); `DeviceCallPermissionGate` — один запрос
  статуса и тестируемые ветки; `NativeBridge.ProcessRunner`; SFTP ProxyJump с
  host key на каждом прыжке; `DeviceGeofenceProvider` (consent/кэш/без
  координат); Android FGS звонка `camera|microphone`, динамическая
  launcher-иконка (`activity-alias`), OEM JobScheduler/boot/подсказки,
  instrumented-тесты; JS-тесты расширения и Rust-job в CI, обновлённый
  `tool/dev_check.ps1`.
- **UI:** адаптивный «V2: AI и медиатека» (`lib/ui/v2/`): AI-центр/провайдеры/
  fallback chain/менеджер моделей/Privacy Gate, «Спроси галерею»/умная очистка,
  питание/OneClickPowerSetup, Offline-галерея, Telegram-мост, голосовой
  помощник, 7 модулей ПРО; локализация ru/en/de/es, Semantics, состояния
  загрузки/пусто/ошибка.
- **Документация и безопасность:** `docs/ADR-002-lansync-v2-native-core.md`,
  `docs/DONORS.md`, обновлены `docs/PLAN.md`, `docs/THREAT_MODEL.md`,
  `docs/E2E_CHECKLIST.md`, `docs/DEV_SETUP.md`, `docs/BACKUP.md`,
  `docs/PRIVACY_CLOUD.md`, `docs/RELAY.md`, `docs/UPDATES.md`.
- **Итоги проверок v2.0 (локально, 30.12.2026):** `flutter analyze --no-pub` —
  0 issues; `dart format`; `dart tool/l10n_scan.dart` — 0 замечаний (2078
  статических строк, 180 динамических, 498 полей/шаблонов); `secret_scan` — 0;
  `dependency_audit` — OK (201 пакет, локальный `omnicore_sdk` в `packages/`);
  `osv_audit` — 0 уязвимостей; SBOM CycloneDX 1.5; `flutter test --no-pub
--coverage` — **1484 passed, 4 skipped, 0 failed**; покрытие: **75.6%**
  исходный код без `*.g.dart` (62326/82422), **85.1%** бизнес-логика
  (44164/51898), сырой lcov **69.5%** (66558/95740); CI-гейт `--min 85
--min-overall 75` пройден; Rust — **283 теста**, clippy/fmt зелёные.
  Целевые 80/90 из ТЗ v2.0 не достигнуты из-за большого объёма новых
  платформенных адаптеров/UI без физического оборудования — зафиксировано
  честно.
- **Честные ограничения v2.0:** физические устройства Android 14–16/камеры/
  микрофоны, GPU 6 ГБ VRAM/32 ГБ RAM/NVMe, Windows Session 0 admin-сессия,
  Telegram API ID/аккаунт и реальный grammers-клиент, реальные ключи AI,
  production TURN/relay и Windows Authenticode-сертификат в среде агента
  недоступны; достижимый код покрыт Rust/Dart/виджет-тестами, loopback/
  fake-адаптерами и CI, ручная приёмка перечислена в `docs/E2E_CHECKLIST.md`.
  AVIF-энкодера в `image` нет (нативный канал + fallback WebP), sqlite-vec без
  расширения использует точный int8-fallback, int8 512/768 dim = 512/768 байт
  (128/192 байта — Packed2).

## Что нового в v4.0.0 (онбординг 2.0, поиск и палитра, темы/бренд, доступность, покрытие ≥75/85)

- **Онбординг 2.0**: пятишаговый мастер первого запуска (язык, тема и акцент → профиль, категории, корневая папка, лимит скорости и порог батареи → сопряжение → напоминания/расписание бэкапов 3-2-1 → итоговый чек-лист безопасности) с прогрессом, кнопками «Назад/Далее/Пропустить», сохранением `onboardingVersion=2`/`onboardingProfile`, адаптивом 320dp–4K и Semantics. Повторный запуск доступен из палитры и поиска настроек; существующие пользователи с `onboardingSeen=true` мастер повторно не видят.
- **Умный поиск и командная палитра**: `FuzzyMatcher` (нормализация регистра/`ё→е`/диакритики, subsequence, бонусы за начало слова/подряд идущие символы, штрафы), глобальный поиск по файлам, Vault, контактам, чату, вложениям, журналу, правилам автоматизации и каталогу настроек с ранжированием и лимитами (10k записей — тест производительности); палитра `Ctrl+K` с фильтрами Все/Файлы/Vault/Чат/Настройки/Действия/Правила, подсветкой совпадений, клавиатурной навигацией (стрелки/Enter/Escape/Tab/Alt+1…7), недавними запросами, debounce и отменой устаревших результатов.
- **Темы, иконки и бренд**: `ThemeStudioDialog` — режим system/light/dark, акценты teal/blue/indigo/violet/orange, внутриприложенческий стиль значков `brand`/`mono`/`classic`, плавность анимаций, живой предпросмотр и сброс; `MaterialApp` слушает KV и применяет reduce motion (`MediaQuery.disableAnimations`), `LanSyncAppearanceScope`, `LanSyncBrandMark` с Semantics; выразительные переходы страниц Android/Windows, focus/hover-цвета, контраст AA (тесты `lanSyncContrastRatio` для всех акцентов в light/dark).
- **Доступность**: Semantics-заголовки/метки и `ExcludeSemantics` для декора, тач-таргеты ≥44–48 dp, масштаб текста 2.0 на 320dp без overflow в онбординге/палитре/студии темы/новых диалогах, видимый фокус и клавиатурная навигация.
- **Качество и цепочка поставок**: `tool/secret_scan.dart` (PEM/AWS/Google/GitHub/Slack/секретные присваивания, исключения учебных плейсхолдеров) добавлен шагом CI; fuzz/property-тесты (`v40_property_fuzz_test.dart` и существующий `fuzz_security_test.dart`), бенчмарки, покрытие **≥75% исходного кода без `*.g.dart` и ≥85% бизнес-логики** (CI-гейт `--min 85 --min-overall 75`); документация: README, `docs/PLAN.md`, `docs/THREAT_MODEL.md`, `docs/BACKUP.md`, `docs/DEV_SETUP.md`, `docs/E2E_CHECKLIST.md`, `docs/UPDATES.md`, `docs/WINDOWS_SIGNING.md`, `docs/ADR-001-multidevice-cloud-call.md`, `docs/PRIVACY_CLOUD.md`, `docs/RELAY.md`.
- **Итоги проверок v4.0.0:** `flutter analyze --no-pub` — 0 issues; `dart format`; `dart tool/l10n_scan.dart` — 0 замечаний; `dart tool/dependency_audit.dart` — OK; `dart tool/osv_audit.dart` — 0 уязвимостей; `dart tool/secret_scan.dart` — секретов не найдено; SBOM CycloneDX 1.5 (199 компонентов); локальный полный прогон без MSVC (SQLCipher-hooks временно отключены): **1095 passed, 5 skipped, 2 ожидаемых падения `ci_v36`/`ci_v39`** (тесты проверяют наличие `hooks:`/`source: sqlcipher` в `pubspec.yaml`; в CI с восстановленными hooks и SQLCipher проходят — **1098 passed, 4 skipped, 0 failed**); покрытие: **76.8%** исходный код без `*.g.dart` (45030/58669), **87.0%** бизнес-логика (29464/33860), сырой lcov **71.3%** (47668/66821); CI-гейт `--min 85 --min-overall 75`; версия `4.0.0+33`.
- **Ограничения v4.0.0**: реальные Windows Authenticode-подписи EXE/установщика/MSIX по-прежнему требуют `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` (в CI — dry-run); физический E2E Windows↔Android (3+ устройства, Wi-Fi↔LTE, реальные камеры/микрофоны, TURN-хостинг, OEM-прошивки) в среде агента недоступен — автоматизирован loopback/эмулятором/тестами и зафиксирован в `docs/E2E_CHECKLIST.md`; геозоны правил требуют платформенного `GeofenceProvider` (координаты не хранятся в правилах/истории).

## Что нового в v3.11.0 (видеозвонок 1:1 WebRTC/DTLS-SRTP, Chat 3.0 и групповые ключи)

- **E2EE видеозвонок 1:1**: `VideoCallService` + `WebRtcGateway` на `flutter_webrtc 1.8.0` (Android/Windows), signaling `video_call_invite/accept/reject/ice/end` поверх E2EE `SecureConnection`, ICE host/STUN/TURN (env `LAN_SYNC_TURN_URL`/`LAN_SYNC_TURN_USERNAME`/`LAN_SYNC_TURN_CREDENTIAL`, `relayOnly`), входящий/исходящий вызов, mute, вкл/выкл камеры, переключение фронтальной/основной камеры, динамик/наушник, PiP/сворачивание, таймер, история звонков (`CallKind.video`), разрешения камеры/микрофона с объяснением и кнопкой настроек, уведомления/foreground-хук Android, ICE restart при смене сети, автоматическая очистка треков/peer connection при завершении/ошибке/таймауте/dispose. UI `VideoCallOverlay` + `VideoCallHistoryDialog`; signaling/состояния покрыты loopback-тестами на fake-медиа (`test/v311_video_call_test.dart`, `test/v311_webrtc_gateway_test.dart`).
- **Chat 3.0**: Drift schema v11 (`thread_root_id`, `deleted_at`, `deleted_by`, `waveform_json`, `media_mime`, таблица `chat_message_histories`), ветки/цитаты с keyset-пагинацией и счётчиками, редактирование с историей и откатом (`revertMessageEdit`), мягкое удаление `deleteMessageWithHistory` с историей и заглушкой в UI/экспорте/поиске, голосовые с волной (WAV/PCM16 → нормализованные амплитуды, лимит 256), видеосообщения (`sendVideoMessage`, лимиты размера/длительности/MIME), поиск по вложениям (`searchAttachments`), RPC `chat_history_request`, совместимость со старыми пирами/экспортами. UI: `ChatThreadDialog`, `ChatMessageHistoryDialog`, волна в пузыре, выбор видео, кнопки ветки/истории.
- **Шифрованные групповые ключи**: `GroupKeyService` — случайный 32-байтовый AES-256 ключ на эпоху, обёртка X25519 (эфемерная пара + статический ключ участника из `PairedDevices.x25519PublicKey`) + HKDF-SHA256 + AES-256-GCM с AAD `groupId|epoch|memberDeviceId`, Ed25519-подпись конверта, хранение только обёрнутых конвертов в `chat_group_key_envelopes`, ротация при изменении состава/исключении участника (исключённый не получает новую эпоху), `sendEncryptedGroupMessage` (`kind=group_encrypted` на wire, расшифровка при приёме), RPC `chat_group_key_envelope`, авто-рассылка конвертов участникам; `ChatGroupKeysDialog` показывает эпохи/отсутствующие ключи и ротацию. Тесты `test/v311_group_keys_test.dart`, `test/v311_chat3_test.dart`.

## Что нового в v3.10.0 (мультиустройство, облако в одно нажатие, потоковые SFTP/инкрементальные бэкапы, медиа, Vault autofill 2.0, Rules 4.0)

- **Мультиустройство 3+ и адресная передача**: Drift schema v11 (роли/метки/ключи/сетевые политики/отзыв/присутствие в `PairedDevices`, маршрут в `TransferHistory`; X25519-ключ пира сохраняется при сопряжении); `DeviceRegistryService` (роли owner/trusted/guest, группы, политики auto/lanOnly/cloudOnly/wifiOnly/mobileAllowed, отзыв/восстановление без влияния на других, presence/cache, события); `TransferRouterService` — выбор одного/нескольких получателей, матрица «кому × что (файлы/папки, буфер, текст, ссылка, чат, фото-бэкап, контакт/Vault) × сеть», fallback LAN→облако, офлайн-очередь в KV без секретов, независимые лимиты скорости/очереди на пира, пауза/возобновление/отмена/повтор, фактический маршрут и причина; UI `SendToDeviceDialog` с активными заданиями и отчётом.
- **Облако по мобильной сети в одно нажатие**: `CloudModeService` — тумблер «Облако» на дашборде/в настройках, явное согласие на облако и мобильные данные, режимы Wi-Fi only/мобильные данные/роуминг запрещён, пауза при экономии заряда, месячный лимит трафика, квитанции и журнал подключений без секретов, kill switch, авто-поиск/подключение сопряжённых устройств через relay, автопереключение LAN↔облако, keepalive/переподключение; `RelayTunnelService` учитывает токены/отзыв/трафик, `CloudAccessToken` — короткоживущие Ed25519-токены комнат; `tool/relay_server.dart` поддерживает `--auth-public-key`/`LAN_SYNC_RELAY_AUTH_PUBLIC_KEY` (401/403, метрики `auth_failures_total`, `/health` authRequired), сохраняя обратную совместимость без ключа; relay остаётся слепым транспортом (негативные тесты недешифруемости). UI `CloudModeDialog`.
- **Потоковый SFTP и инкрементальные бэкапы**: `BackupTargetAdapterStreaming`/`SftpSessionStreaming` — потоковая загрузка/скачивание чанками ≤256 КиБ без полной буферизации, `.part`-докачка, SHA-256 до rename, лимиты/прогресс; `IncrementalBackupService` — цепочка полный `.lsyncfull` + инкременты `.lsyncinc` (изменения/вставки/удаления по PK), манифест `lan-sync-backup-chain.json`, шифрование AES-256-GCM ключом эпохи (AAD с chainId/pointId/sequence), обёртка ключа PBKDF2 ≥100k + AES-GCM, восстановление на любую точку (с проверкой всей цепочки до записи), верификация, ретенция без разрыва цепочки, ротация ключа/смена фразы, очистка `.part`, совместимость со старыми `.lsyncbackup`; UI `BackupChainDialog`; экспорт/импорт настроек внешних целей без секретов (`BackupTargetService.exportConfigJson/importConfigJson`).
- **Медиа-галерея и предпросмотр**: `MediaGalleryService` (единая лента фото/видео/голосовых из индекса и чата, фильтры типа/периода/источника, поиск, пагинация, проверка путей/существования/лимитов), `MediaPreviewCache` (дисковый LRU-кэш 128 МиБ), `ExifSanitizer` (удаление EXIF/XMP/GPS из JPEG, метаданных PNG/WebP без перекодирования пикселей), `MediaGalleryDialog` с предпросмотром изображений/видео/аудио и сохранением без EXIF.
- **Vault autofill 2.0**: HTTP-мост 127.0.0.1:48731 API v2 (`/api/ping` capabilities, `/api/entries` с маскированием и origin binding, `/api/password`, `/api/totp` без выдачи секрета, `/api/card` с CVV только по явному запросу, `/api/address`, `/api/passkeys`, `POST /api/passkey/assertion` — WebAuthn ES256 с проверкой rpId/origin/challenge и инкрементом signCount), rate-limit, security-заголовки, CSP; расширение `browser_extension` 2.0.0 (логины, TOTP, карты, адреса, passkey assertion через MAIN-world hook, онбординг, CSP, без eval/innerHTML/удалённых скриптов; JS-тесты `browser_extension/test`).
- **Rules Engine 4.0**: новые триггеры `charging`, `geofence` (без координат: только zoneId/метка + инъектируемый провайдер), `timeReached`, `NetworkState` (wifi/mobile/roaming/offline/trusted/metered); конструктор предусловий `RuleCondition` (AND/OR, глубина ≤6/64 узла, операторы eq/neq/gt/gte/lt/lte/contains/glob/in, лимиты значений), dry-run с пошаговой трассировкой всех 11 действий без побочных эффектов, лимиты правил (200)/полей/cron/частоты webhook (10/мин, 60/час), подписанные Ed25519 ревизии правил (`RuleRevisionStore`, 50 ревизий) с проверкой и откатом; UI-конструктор условий и диалог истории версий.
- **Надёжность фона и диагностика**: Android `getBackgroundRestrictions` (OEM/экономия заряда/ограничение фона/API 35), `BatteryDiagnosticsService` + диалог «Фон и батарея» с рекомендациями; `BackgroundResumeService` возобновляет прерванные перезапуском загрузки/скачивания с cooldown; `LogExportService` с обязательной редакцией секретов и каталогом кодов ошибок/рекомендаций (экспорт из диалога диагностики); `NativeBridge.getNetworkTransport` для мобильных политик/правил; `tool/secret_scan.dart` в CI.
- **Проверки v3.10.0–v4.0.0:** `flutter analyze --no-pub` — 0 issues; `dart format`; `dart tool/l10n_scan.dart` — 0 замечаний; `dependency_audit` — OK; `osv_audit` — 0 уязвимостей; `secret_scan` — секретов не найдено; SBOM CycloneDX; локальный полный прогон и покрытие — см. итоги проверок `v4.0.0` выше; CI-гейт `--min 85 --min-overall 75`.

## Что нового в v3.9.0 (backpressure v2, known_hosts/парольный SFTP IT, защита обновлений, OSV/SCA, покрытие)

- **Backpressure-окно v2**: `SecureConnection` согласует опциональную capability `flow: 1` в hello/hello_ack; получатель подтверждает обработанные и записанные/распакованные байты кумулятивным `chunk_ack`, отправитель ждёт окно ≤ 16 МиБ (настраиваемое `maxInFlightChunkBytes`), ведёт метрики `flowControlPaused/Resumed` и счётчики; пиры без `flow` продолжают работать без окна. Покрыто `test/backpressure_v2_test.dart` (включая медленного получателя, legacy-пир, timeout/cancel).
- **SFTP: импорт `known_hosts` и ротация отпечатка**: парсер `lib/core/backup/sftp_known_hosts.dart` понимает обычные записи, `[host]:port`, hashed-формат `|1|salt|hash` (HMAC-SHA1), wildcard `*`/`?`, отрицания `!`, пропускает `@cert-authority`/`@revoked`, определяет тип ключа (Ed25519/ECDSA/RSA). В форме SFTP — диалог импорта (вставка или выбор файла, поиск по host/port, выбор найденного отпечатка) и обязательное подтверждение ротации при изменении сохранённого отпечатка; TOFU по-прежнему отсутствует.
- **SFTP: докачка `.part` и SHA-256 до rename**: загрузка пишет стабильный `.<имя>.part`, докачивает с сохранённого смещения, перезаписывает при лишних байтах, оставляет `.part` только при сетевом обрыве/таймауте, потоково считает SHA-256 файла на сервере и сверяет с локальным до `rename` (несовпадение удаляет temp и отклоняет загрузку).
- **SFTP: парольная авторизация в реальном OpenSSH CI-IT**: job `sftp-integration` включает `PasswordAuthentication yes`, создаёт пользователя `sftptest` и передаёт `LAN_SYNC_SFTP_IT_PASSWORD`; тест проверяет полный цикл по паролю и отказ неверного пароля (`auth`).
- **Защита неподписанных обновлений**: legacy-манифест без Ed25519-подписи допускается только напрямую с GitHub по HTTPS и помечается предупреждением в настройках, на баннере, в журнале (`warning`) и в диалоге установки; Windows-файл без Authenticode-подписи допускается только при подписанном манифесте, иначе отклоняется; недействительная подпись/SHA-256/размер отклоняются с удалением `.part`; откат проверяет подписанный манифест релиза.
- **SCA/OSV и цепочка поставок**: `tool/osv_audit.dart` проверяет hosted-пакеты `pubspec.lock` через OSV API (батчи, ретраи, тайм-ауты, без передачи кода/секретов) и включён обязательным шагом CI рядом с `dependency_audit.dart` и SBOM CycloneDX.
- **Тесты и локализация**: добавлены `test/backpressure_v2_test.dart`, `test/sftp_known_hosts_test.dart`, `test/v39_coverage_test.dart`, `test/v39_services_test.dart`, расширены `test/backup_sftp_test.dart`, `test/backup_targets_ui_test.dart`, `test/update_mirror_v330_test.dart`, `test/sftp_integration_test.dart`; новые строки переведены на en/de/es (`dart tool/l10n_scan.dart` — 0 замечаний).
- **Проверки v3.9.0:** `flutter analyze --no-pub` — 0 issues; `dart tool/l10n_scan.dart` — 0 замечаний; `dart tool/dependency_audit.dart` — OK; `dart tool/osv_audit.dart` — 0 уязвимостей; локальный полный прогон (без MSVC, SQLCipher-hooks временно отключены): **755 passed, 5 skipped (SQLCipher + 4 SFTP IT), 0 failed**; покрытие: **70.5%** исходный код без `*.g.dart` (31448/44581), **80.5%** бизнес-логика (19827/24615), сырой lcov **65.4%** (33703/51570); CI-гейт `--min 80 --min-overall 70`; версия `3.9.0+30`.
- **Ограничения v3.9.0:** Windows Authenticode-подписи EXE/установщика/MSIX по-прежнему требуют `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` (в CI — dry-run self-signed); SFTP ProxyJump/jump host и полностью потоковая загрузка 512 МиБ без буферизации не входят в этот релиз; физический E2E на реальных Windows/Android-устройствах, мобильной сети и камерах не выполнялся; крупные направления плана v3.10.0–v4.0.0 (мультиустройство/выбор сети, облако в одно нажатие, видеозвонок, инкрементальные бэкапы) остаются запланированными в `docs/PLAN.md`.

## Что нового в v3.8.0 (SFTP-цели 3-2-1, реальный OpenSSH-интеграционный тест, надёжность)

- **Бэкап 3-2-1: SFTP-цели (SSH)**: третий тип внешнего хранилища на `dartssh2 ^4.5.1` — адрес `sftp://host[:port]` без пути/userinfo/query, папка относительным путём от домашней папки пользователя, авторизация по паролю SSH или приватному ключу PEM (OpenSSH, PKCS#1 RSA, SEC1 EC; Ed25519/RSA/ECDSA; опциональная парольная фраза). Обязательный закреплённый SHA-256-отпечаток ключа сервера (`SHA256:...` из `known_hosts`/`ssh-keygen -lf`) проверяется в `onVerifyHostKey` при каждом подключении (сравнение постоянного времени, без TOFU; несовпадение — отказ с предупреждением о MITM). Загрузка через временный `.<имя>.part-<random>` + rename с очисткой при сбое; `probe`/`list`/`download`/`delete` с таймаутами 20/30 с, лимитом скачивания 512 МиБ, запретом симлинков и папок при скачивании, идемпотентным удалением и ретраями только для сети/таймаута подключения. Ошибки SFTP/SSH/ключей маппятся в понятные сообщения и редактируются от пароля, ключа и парольной фразы.
- **Секреты и модель**: новые поля `BackupTargetSecretFields.privateKey`/`privateKeyPassphrase` (сырой режим для парольной фразы, trim для PEM), `allowedSecretFields` (необязательная фраза не удаляется при пересохранении, но чистится при смене типа авторизации), `hostKeyFingerprint` в несекретном JSON конфига, нормализация/валидация отпечатка, строгая валидация endpoint/логина/порта/`remotePath`.
- **UI и локализация**: в форме внешнего хранилища — тип «SFTP (SSH)», выбор «Пароль SSH»/«Приватный ключ SSH», многострочное поле PEM, поле парольной фразы, поле отпечатка с подсказкой, скрытие неактуальных HTTP-переключателей; подсказки о сохранённых секретах, описание цели `SFTP · Ключ SSH · user@host:port/папка`; переводы en/de/es для всех новых подписей, подсказок и сообщений (`dart tool/l10n_scan.dart` — без замечаний).
- **Тесты SFTP**: `test/backup_sftp_test.dart` (fake-session: fingerprint/ключи/секреты, probe/папка/файл/MITM/retries, полный маппинг ошибок и redaction, list/upload temp+rename+cleanup/download лимиты/symlink/delete, фабрика); сервисные тесты CRUD/слияния/очереди для SFTP; UI-тест формы и панели; `test/sftp_integration_test.dart` — реальный OpenSSH-сервер (host key mismatch/accept, ключ с фразой и без, неверные фраза/пароль, цикл upload/list/download/delete); `test/sftp_l10n_test.dart`; `test/ci_v38_test.dart`.
- **CI**: новый job `sftp-integration` (ubuntu-latest) поднимает локальный `sshd` с `internal-sftp` на `127.0.0.1:2222`, генерирует host/client ключи (в т.ч. зашифрованный), задаёт `LAN_SYNC_SFTP_IT*` и запускает `flutter test --no-pub test/sftp_integration_test.dart`; job входит в общий workflow `Build Android & Windows` перед авто-релизом.
- **Аудит надёжности**: отрицательные/негативные сценарии SFTP (path traversal, симлинк, гигантский файл, занятая файлом папка, ошибка rename/delete, MITM, неверная фраза, пробелы в пароле, очистка временного файла), проверка отсутствия секретов в KV/сообщениях; `dart tool/dependency_audit.dart` — OK для `dartssh2` и транзитивных пакетов; `whats new`/docs обновлены (`docs/BACKUP.md`, `docs/THREAT_MODEL.md`, `docs/DEV_SETUP.md`, `docs/E2E_CHECKLIST.md`, `docs/PLAN.md`).
- **Проверки v3.8.0:** `flutter analyze --no-pub` — 0 issues; локальный полный прогон (без MSVC, SQLCipher-hooks временно отключены): **712 passed, 4 skipped (SQLCipher + 3 SFTP IT), 0 failed**; покрытие: **67.4%** исходный код без `*.g.dart`, **78.1%** бизнес-логика, сырой lcov **62.6%**; CI-гейт `--min 75 --min-overall 63`; версия `3.8.0+29`.
- **Ограничения v3.8.0:** Windows Authenticode-подписи EXE/установщика/MSIX не выполняются без `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` (в CI — dry-run self-signed, см. `docs/WINDOWS_SIGNING.md`); backpressure-провайдер `SecureConnection` в production не подключён (`web_socket_channel`/`dart:io WebSocket` не отдают `bufferedAmount`; защита — watchdog, таймауты, лимиты; протокольное окно подтверждений — в `docs/PLAN.md`); SFTP host key вводится вручную (без импорта `known_hosts`/TOFU), парольная авторизация SFTP в CI-IT не проверяется (только ключи; пароль покрыт unit/UI-тестами); ручной E2E на физических Windows/Android-устройствах не выполнялся.

## Что нового в v3.7.0 (безопасность Vault/Share/webhook, Sync Resilience, Chat 2.1, внешние бэкапы, Clipboard 2.0, Remote Browser 2.1)

- **Vault Import 2.0**: поддержка keyfile KeePass (XML v1/v2, 32 байта, hex, произвольный файл; KDBX 3.1/4.x, пароль+keyfile и keyfile-only); расшифровка в `Isolate.run`; ограниченная распаковка `.1pux`/`.kdbx` (защита от decompression-bomb, лимиты 50 МиБ/20 000 записей); предпросмотр импорта без паролей с дедупликацией и политиками «Пропустить дубликаты/Заменить существующие/Добавить всё равно», отчёт «добавлено/заменено/пропущено», сохранение истории паролей; локализованы шаблоны защищённых заметок.
- **Share Links 2.0**: пароль на ссылку (Argon2id/PBKDF2-хеш, без plaintext), HTML-страница разблокировки с одноразовым nonce, серверные сессии в памяти и cookie `lansync_share` (Path/HttpOnly/SameSite=Strict/Secure при TLS), защита от перебора и временная блокировка, журнал доступов (20 событий), причины отзыва, fail-closed при повреждённом пароле, Range 206/416 с учётом лимита скачиваний и continuation, QR/журнал в UI и веб-кабинете, автоочистка `pruneShareLinks()` с остановкой сервера; предупреждение при HTTP без TLS.
- **Relay 2.0**: собственный WebSocket-слой с корректным RFC6455-фреймингом и ограничением буферов, `RelayConfig` (env/CLI), TTL комнат, per-IP/общие лимиты, `/readyz`, graceful shutdown (SIGINT/SIGTERM), backpressure `1013`, защита частичных кадров, метрики `rooms_expired/backpressure/frame_timeouts`, устранённые OOM/краши на huge-length и битом query/заголовках; Docker на закреплённом Dart/Debian runtime, `docs/RELAY.md` обновлён.
- **Sync Resilience**: исправлен deadlock отмены во время паузы; idle-таймаут приёма и немедленный abort при ошибке чанка/SHA; отменяемая отдача `file_pull`; watchdog передач и цикла с переводом в `failed`/`error`, записью в журнал и снятием `_activeSync`; поля `stalled/stallReason/lastProgressAt` в snapshot; health-пункт `sync_engine`. Провайдер backpressure в `SecureConnection` опциональный: `dart:io WebSocket`/`web_socket_channel` не предоставляют `bufferedAmount`, поэтому в production он не подключён — защита обеспечивается watchdog, таймаутами и лимитами.
- **Rules Engine: webhook-действие**: HTTPS-URL только из явного allowlist origin, проверка DNS до подключения и пиннинг проверенного IP (SNI/сертификат по hostname), запрет приватных/служебных IPv4/IPv6, редиректов и прокси, лимиты запроса/ответа/таймауты, санитизированная история, dry-run без сети/DNS, UI-редактор и диалог «Разрешённые адреса webhook».
- **Chat 2.1**: Drift schema v10 (`is_pinned/pinned_at`, `chat_thread_pins`, индексы), keyset-пагинация по всей истории, SQL-поиск с фильтрами (тип/отправитель/период/закреплённые), закреплённые сообщения (лимит 50) и чаты, галерея вложений с фильтрами, экспорт всей переписки (включая шифрованный `.lsyncchat`: PBKDF2-HMAC-SHA256 100k + AES-256-GCM с AAD), адаптивный UI.
- **Бэкап 3-2-1 2.0**: внешние цели WebDAV (Basic/Bearer) и S3-совместимые (SigV4: MinIO, R2 и др.) без новых зависимостей; шифрование до отправки, `sha256` в конверте, ретенция только своих файлов, очередь с backoff (5 попыток), проверка/восстановление из внешней цели, секреты только в `SecretStore`, UI-менеджер целей; `docs/BACKUP.md`. SFTP в релиз не входит (требует отдельного SSH-пакета и ревью).
- **Remote Browser 2.1**: серверная пагинация/сортировка, мультивыбор и пакетные скачивание/удаление/очередь, загрузка в текущую папку, переименование/удаление папок (непустая — с подтверждением), выбор конфликта скачивания (заменить/новое имя/пропустить, «применить ко всем»), live-поиск, отмена активной операции, офлайн-очередь с `remoteQueueAuto`, backoff/повтором и дедупликацией.
- **LAN Clipboard 2.0**: изображения и файлы (Android `FileProvider`/URI, Windows CF_DIB/PNG/CF_HDROP), лимиты 16 МиБ/20 файлов/100 МиБ/200 МиБ, приём только по opt-in, автоочистка буфера и temp, дедупликация автоотправки, история с типами и маскированием секретов, вкладки «Текст/Изображение/Файлы» в карточке буфера.
- **Качество и CI**: `tool/verify_release.dart` проверяет опубликованный релиз (8 ассетов, подпись, хеши, зеркало, Range 206) в release-workflow; Android emulator smoke API 36 (установка x86_64 APK, запуск, UI-проверка) и Windows installer smoke (тихая установка/запуск/удаление) в CI; dry-run Authenticode на временном self-signed сертификате; `l10n_scan` проверяет 1236 статических строк, 173 динамических шаблона и 335 полей/шаблонов (0 замечаний), DE/ES на паритете.
- **Проверки v3.7.0:** `flutter analyze --no-pub` — 0 issues; локальный полный прогон (без MSVC, SQLCipher-hooks временно отключены): **686 passed, 1 skipped (SQLCipher), 0 failed**; покрытие: **67.4%** исходный код без `*.g.dart` (29423/43657), **78.4%** бизнес-логика (18771/23940), сырой lcov 62.5% (31677/50646); CI-гейт `--min 75 --min-overall 63`; релиз `v3.7.0+28`.
- **Ограничения v3.7.0:** SFTP-цели бэкапа не реализованы; Windows Authenticode-подписи EXE/установщика/MSIX не выполняются без `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` (в CI — dry-run self-signed, см. `docs/WINDOWS_SIGNING.md`); backpressure-провайдер `SecureConnection` в production не подключён (см. Sync Resilience).

## Что нового в v3.6.0 (прямой импорт Vault, динамическая локализация, relay и покрытие)

- **Vault: прямой локальный импорт 1Password и KeePass**:
  - `Импорт 1Password .1pux` — разбор `export.data` 1Password 8
    (`overview/details`, логин, пароль, URL, заметки, TOTP-ссылка,
    плоские `fields/urls`);
  - `Импорт KeePass .kdbx` — KDBX 3.1/4.x: AES-KDF, Argon2d, Argon2id;
    AES-256-CBC и ChaCha20; gzip; защищённые поля Salsa20/ChaCha20; проверка
    SHA-256 заголовка, HMAC заголовка и блоков, `streamStartBytes` (KDBX3);
    лимиты 50 МиБ / 20 000 записей, явные ошибки для Twofish/keyfile;
  - пароль `.kdbx` вводится в отдельном диалоге, используется только в памяти,
    не сохраняется и не логируется; записи сразу шифруются AES-256-GCM с AAD;
    фикстуры и тесты — `test/vault_external_import_test.dart`.
- **Динамическая локализация**: `tool/l10n_scan.dart` проверяет и статические
  строки, и интерполированные шаблоны (998 + 154 на en/de/es); закрыты
  оставшиеся динамические сообщения (ошибки, статусы, «из N», рецепты,
  web-кабинет, TOTP, передача), добавлены правила единиц/множественных форм
  для de/es, тесты плюрализации и новых строк; словари DE/ES на паритете.
- **Relay**: исправлена утечка `activeConnections` и «зависших» комнат при
  массовом закрытии пар (подписка создаётся сразу при подключении, закрытие
  учитывается по `onDone`/`onError`, партнёр закрывается до отмены подписки);
  добавлены нагрузочный тест 12 пар × 4 кадра, тест лимита комнат `maxRooms`
  (HTTP 503 + `rejected_total`) и тест обрыва ожидающего сокета.
- **Правила и заметки**: 5 новых шаблонов Rules Engine (ночная синхронизация
  по cron, синхронизация при смене сети, очистка после синхронизации, событие
  чата → буфер обмена, уведомление о вложении); шаблоны защищённых заметок
  Vault (Wi-Fi, банковская карта, документы, сервер, восстановление).
- **UI/надёжность**: исправлены overflow на узком экране в секциях
  уведомлений и автозаполнения, конфликтной политике (`isExpanded`/ellipsis),
  устранена гонка таймера QR-приглашения при закрытии экрана; добавлены
  виджет-тесты `test/ui_coverage_v36_test.dart`,
  `test/ui_sections_v36_test.dart`.
- **CI**: сборка Android APK повторяется до 4 раз с паузой при сетевых сбоях
  Maven Central (HTTP 429) в `build.yml`/`release.yml`; добавлены
  `docs/WINDOWS_SIGNING.md` (полная инструкция Authenticode/MSIX, секреты
  `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` в репозитории не заданы —
  ограничение зафиксировано) и тест `test/ci_v36_test.dart`.
- **Проверки v3.6.0:** `flutter analyze --no-pub` — 0 issues, `dart format`
  чистый, `dart tool/l10n_scan.dart` — 998 статических строк и 154
  динамических шаблона переведены на en/de/es без замечаний; набор — **451
  тест** (локально в обходном режиме без SQLCipher-hooks: 450 passed, 1
  платформенный skip; в CI с SQLCipher — полный прогон); покрытие
  `tool/coverage_summary.dart`: исходный код без `*.g.dart` — **60.9%**
  (21180/34781), сырой lcov включая `app_database.g.dart` — 56.2%
  (23366/41559), бизнес-логика без UI и `*.g.dart` — **74.1%**
  (13870/18708); гейт `tool/coverage_gate.dart` требует ≥60% по исходному
  коду без `*.g.dart` и по бизнес-логике — оба порога пройдены; релиз
  `v3.6.0+27` с 8 ассетами и подписанным манифестом.

## Что нового в v3.5.0 (Android 16, локализация до паритета, покрытие ≥60%, P0–P3)

- **Android 16 / API 36**: `compileSdk`/`targetSdk` подняты до 36, Kotlin
  2.5.0, Gradle 9.9.4, `androidx.core:core` 1.20.0; в манифесте включён
  `android:enableOnBackInvokedCallback="true"` (предиктивный «назад»).
  Диапазон поддержки — Android 10–16 (API 29–36).
- **Windows Authenticode**: в `release.yml` добавлена проверка подписи MSIX
  через `signtool verify /pa /fd SHA256`; при наличии секретов
  `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` подписываются exe,
  установщик и MSIX, без сертификата workflow не падает и фиксирует статус
  «не подписано» (инструкция — в `docs/THREAT_MODEL.md` и README).
- **Качество и CI**: добавлен гейт покрытия бизнес-логики
  (`tool/coverage_gate.dart`, порог 60%; фактически **74.1%** при общем
  покрытии 53.7%), сводка `tool/coverage_summary.dart` выводит оба
  показателя; CI-сканер `tool/l10n_scan.dart` проверяет перевод всех
  статических `Text(...)`/`context.tr(...)` на en/de/es. Полный набор —
  **427 тестов** (fuzz манифеста/подписи, relay, CSV Vault, dry-run правил,
  clipboard privacy, UI-сценарии и диалоги, БД CRUD, фоновые сервисы).
- **Локализация DE/ES до паритета с EN**: словари пополнены до паритета по
  exact-строкам (1744 EN / 1805 DE / 1804 ES) и динамическим шаблонам
  (524 EN / 532 DE / 532 ES), включая новые строки v3.5 и частые
  динамические сообщения об ошибках; добавлены тесты паритета, отсутствия
  кириллицы/дублей и перевода динамических шаблонов.
- **Relay**: `tool/relay_server.dart` получил `/health`, `/metrics`
  (Prometheus), валидацию ID комнат/устройств, лимит кадра 16 МиБ
  (close 1009), лимит комнат 4096 (HTTP 503), счётчики соединений/пар/байт;
  тесты `test/relay_server_test.dart`, обновлён `docs/RELAY.md`.
- **Vault**: импорт CSV понимает заголовки Chrome/Edge, 1Password, KeePass,
  BOM, OTPAuth-ссылки и fallback по позициям (шифрованные `.kdbx/.1pux`
  предварительно экспортируются в CSV); UI-подсказка обновлена.
- **Rules Engine**: dry-run правила (`RuleAutomationService.dryRunRule`) с
  пошаговой проверкой условий/действий без изменения истории; диалог
  «Проверка правила (dry-run)» в разделе автоматизации.
- **Бэкапы**: при ошибке планового бэкапа `BackupSchedulerService` показывает
  системное уведомление (не чаще раза в сутки).
- **Приватность буфера**: TTL истории 24 ч, `clearHistory()`, маскирование
  секретов в журнале; тесты `test/clipboard_privacy_test.dart`.
- **Центр передач**: выбор лимита скорости на лету (Без лимита / 1 / 2 / 5 /
  10 / 25 МБ/с) с немедленным применением через `engine.reloadSettings()`.
- **UI/вёрстка**: исправлены переполнения в баннере восстановления Vault,
  фильтрах журнала, `SkeletonList`, диалоге проводника, профиле надёжности,
  корзине, чипе здоровья, диалогах устройств, а также утечка
  `TextEditingController` в диалогах парольной фразы и имени профиля.
- **Безопасность/документация**: `docs/THREAT_MODEL.md` обновлён до v3.5.0
  (Authenticode/MSIX, ротация Ed25519, лимиты relay, Android 16); добавлены
  `docs/DEV_SETUP.md` (локальная сборка/MSVC/обходной путь тестов) и
  `docs/E2E_CHECKLIST.md` (ручной E2E-чек-лист Windows+Android и ограничения).
- **Проверки v3.5.0:** `flutter analyze --no-pub` — 0 issues; `dart format`
  чистый; `dart tool/l10n_scan.dart` — 988 статических строк переведены;
  локальные тесты 427/427; CI: analyze, dependency audit, l10n scan, SBOM,
  тесты с покрытием и гейтом, Android APK + apksigner, Windows x64.

## Что нового в v3.4.1 (чат на Android APK, автообновление на ПК)

- **Чат на узких экранах**: шапка чата больше не сжимает заголовок и описание
  в вертикальный столбец — на экранах <720 dp кнопки действий (позвонить,
  журнал звонков, уведомления, экспорт, очистка) перенесены в отдельный
  `Wrap` под заголовком; выбор группы ограничен по ширине и обрезает длинные
  названия.
- **Поле ввода и кнопка «Отправить»**: при открытой экранной клавиатуре
  большая шапка чата сворачивается, чтобы композер не выталкивался за экран;
  в компактном композере убрана лишняя иконка внутри поля, уменьшены отступы,
  кнопки вложений/голоса/отправки — 44 dp, кнопка отправки всегда видна.
- **ПК-версия (Windows)**: кнопка «Автообновление» теперь явно показана в
  левой панели (`AutoUpdateRailButton`: в расширенном режиме — с подписью, в
  компактном — иконка с прогрессом и индикатором новой версии) и в плитке
  быстрых действий дашборда; исправлена вёрстка `NavigationRail.trailing`
  (убран лишний `Expanded`, из-за которого нижние кнопки могли сжиматься и
  уходить за экран на невысоких окнах). Раздел «Устройства и безопасность» →
  «Обновления приложения» по-прежнему содержит кнопку полного цикла
  «Автообновление».
- Проверено на локальном Android-эмуляторе (API 36, 1080×2400, density 420).

## Что нового в v3.4.0 (сопряжение, установщик Windows, мобильная вёрстка, P0–P2)

- **Сопряжение Windows↔Android**: исправлена потеря кадра `pair_ok` при
  закрытии `/pair` (устройство на ПК сохранялось, но телефон получал ошибку);
  сервер теперь гарантированно отправляет подтверждение до закрытия канала,
  закрытие упорядочено (сначала `sink.close`, затем отмена итератора), в
  клиенте улучшено сообщение о неожиданном ответе. Добавлены loopback-тесты
  `test/pairing_flow_v34_test.dart` (QR, 6-значный код, повторные сопряжения,
  неверный код, просроченный QR).
- **Установщик Windows**: Inno Setup получил `SetupLogging=yes`,
  `UsePreviousAppDir=yes`, `RestartApplications=no` и секцию `[Code]`
  `StopRunningApp` (`taskkill` мягко, затем принудительно завершает
  `lan_sync.exe`, включая свёрнутый в трей процесс) перед установкой и
  удалением — это устраняет блокировку замены файлов запущенным приложением.
  В `release.yml` добавлена проверка Authenticode-подписи
  (`Get-AuthenticodeSignature`) для `lan_sync.exe` и установщика, проверка
  MSIX-контейнера и явный шаг проверки подписи манифеста
  (`verify_update_manifest.dart`). Инструкция по SmartScreen/MOTW — в README.
- **Авто-релиз и CI**: `auto-release.yml` перед созданием тега проверяет, что
  `head_sha` совпадает с актуальным `origin/main` и нет более новых активных
  запусков `Build Android & Windows` (иначе пропускает устаревший запуск);
  GitHub Actions обновлены до Node 24-совместимых версий (`checkout@v7`,
  `setup-java@v6`, `upload-artifact@v7`, `download-artifact@v8`,
  `flutter-action@v2.24.0`); добавлен `.github/dependabot.yml` для pub,
  GitHub Actions и Gradle.
- **Обновления**: список зеркал переупорядочен (сначала быстрые, медленный
  `gh-proxy.org` — последним резервом); последнее удачное зеркало кэшируется в
  KV `update_last_mirror` и используется приоритетно; добавлено пользовательское
  HTTPS-зеркало в настройках (`update_custom_mirror`, переносится в бэкап
  настроек); метаданные подписи поддерживают `keyId` и таблицу
  `updateManifestPublicKeys`; ротация ключей и проверка описаны в
  `docs/UPDATES.md`.
- **Android APK: вертикальный текст и мобильная вёрстка**: метрики hero-карточки
  на узких экранах перестраиваются в 1 колонку (2/4 — шире), сетка быстрых
  действий — 1 колонка на телефоне с горизонтальными плитками, 2–4 на
  планшете/ПК; `ExpressiveSectionTitle` ограничивает заголовок/подзаголовок по
  строкам и гибко переносит `trailing`; плитки и чипы больше не сжимают текст в
  вертикальные столбцы; gauge статуса компактнее; секция обновлений перестроена
  в адаптивные `Column`/`Wrap` (канал, откат, зеркало) без переполнений.
  Добавлены widget-тесты узкого экрана (320 px, textScale 1.5).
- **P2**: LAN Clipboard — opt-in автоотправка копируемого текста с фильтром
  паролей/токенов/ключей/PIN, лимитом 4000 символов и паузой; дашборд
  периодически обновляет статусы сопряжённых устройств (батарея/диск/online)
  через `fetchRemoteStatus` + кэш; Vault — импорт Bitwarden JSON (login-записи,
  шифрование AES-256-GCM); relay — `deploy/relay/Dockerfile` и `docs/RELAY.md`
  (Docker + Caddy/nginx TLS); `tool/dev_check.ps1` для локальной проверки.
- **Тесты**: `test/pairing_flow_v34_test.dart`, `test/v34_features_test.dart`
  (фильтр автоотправки, настройки/пауза, импорт Bitwarden, проверки workflow/
  установщика/доков, узкие экраны), расширен `test/update_mirror_v330_test.dart`
  (кэш зеркала, пользовательское зеркало, `keyId`).
- **Проверки v3.4.0:** `flutter analyze --no-pub` — 0 issues; CI: analyze,
  dependency audit, SBOM, тесты с покрытием, Android APK + apksigner,
  Windows x64; релиз v3.4.0 подписывает манифест и публикуется автоматически.

## Что нового в v3.3.0 (Автообновление и зеркала GitHub Releases)

- **Кнопка «Автообновление»**:
  - на дашборде — первая плитка «Быстрые действия» с живым статусом
    (поиск, загрузка с процентом, готово к установке, последняя версия);
  - в AppBar мобильной версии и в `NavigationRail` Windows — иконка
    `AutoUpdateIconButton` с индикатором прогресса и точкой при наличии
    обновления;
  - в «Устройства и безопасность» → «Обновления приложения» — основная
    кнопка «Автообновление» (поиск → загрузка → подтверждение установки);
    «Проверить обновления» осталась для проверки без скачивания.
  - `UpdateService.autoUpdate()` выполняет полный цикл: поиск обновления,
    загрузку с проверкой SHA-256 и переход в `readyToInstall`; установка
    запускается после подтверждения пользователя.
- **Зеркала GitHub Releases** (`UpdateService.defaultMirrorPrefixes`):
  проверены реальные ответы (манифест + HTTP Range 206) — `gh-proxy.com`,
  `gh-proxy.org`, `gh-proxy.cc`, `xsadwsd.kdns.fr`, `tvv.tw`,
  `cdn.gh-proxy.org`. Манифест сначала запрашивается напрямую с GitHub,
  затем с зеркал; файл обновления скачивается с GitHub, а при ошибке/таймауте
  автоматически пробуется каждое зеркало с докачкой `.part` (Range).
  GitHub API (beta-канал, откат) также имеет зеркальный fallback.
- **Безопасность зеркал**:
  - манифест `lan-sync-update.json` подписывается Ed25519 в release-workflow
    (`tool/sign_update_manifest.dart`, секрет `UPDATE_MANIFEST_PRIVATE_KEY`);
    приложение проверяет подпись встроенным публичным ключом
    (`lib/core/updates/update_manifest.dart`). Неподписанный или подменённый
    манифест с зеркала отклоняется; неподписанные манифесты старых релизов
    принимаются только напрямую с `github.com`;
  - в манифест добавлены размеры ассетов (`size`), проверяются SHA-256,
    размер, HTTPS-URL и безопасное имя ассета (без `..` и слэшей);
  - APK по-прежнему проверяется на совпадение сертификата подписи с
    установленным приложением, Windows — на Authenticode (при наличии подписи).
- **UI**: в разделе обновлений отображается источник манифеста (`GitHub` или
  хост зеркала) и обновлённое описание с подписью и зеркалами; новые строки
  переведены на en/de/es.
- **Тесты**: `test/update_mirror_v330_test.dart` — канонизация и проверка
  Ed25519-подписи, отказ неподписанному/подменённому манифесту с зеркала,
  приём legacy-манифеста напрямую с GitHub, полный цикл `autoUpdate()` с
  fallback манифеста и файла на зеркала, отказ небезопасному имени ассета.
- **Проверки v3.3.0:** `flutter analyze --no-pub` — 0 issues; CI: analyze,
  dependency audit, SBOM, тесты с покрытием, Android APK + apksigner,
  Windows x64; релиз v3.3.0 подписывает манифест и публикуется автоматически
  после зелёного CI.

## Что нового в v3.2.0 (Expressive UI и новые возможности)

- **Оформление в духе Material 3 Expressive** (`lib/ui/widgets/expressive.dart`):
  фирменный градиентный знак `LanSyncBrandMark`, «аврора»-поверхность
  `ExpressiveSurface`, заголовки секций с тональными иконками
  `ExpressiveSectionTitle`, плитки быстрых действий `QuickActionTile` и
  круговой индикатор прогресса `SyncGauge` (без бесконечных анимаций).
  Все цвета берутся из `ColorScheme`, поэтому работают светлая/тёмная тема и
  все 5 акцентов.
- **Дашборд 2.0**: hero-карточка с градиентным фоном, метриками и статусом,
  сетка из 8 быстрых действий (быстрая отправка, фото-бэкап, удалённый
  проводник, мои устройства, найти устройство, чат, все инструменты,
  настройки), лист «Все инструменты» (машина времени, ссылки, диагностика,
  поиск, горячие клавиши, оформление), карточка состояния с круговым
  прогрессом и оценкой времени до завершения (ETA), карточка сопряжённых
  устройств (online по E2EE-соединениям, батарея/зарядка/свободное место из
  кэша статусов, последняя синхронизация), лента последних событий журнала.
- **Новые действия и функции**:
  - кнопка «Отправить файлы» на дашборде — выбор файлов через `file_picker`
    и внеочередная отправка через `SyncEngine.handleSharedFiles`;
  - **шаблоны LAN Clipboard** (`ClipboardSnippetStore`): сохранение до 20
    текстов/ссылок (до 2000 символов), дедупликация, вставка в поле одним
    нажатием и удаление; хранятся локально в шифрованной БД (KV
    `clipboard_snippets`), не входят в переносимые настройки и не пишутся в
    журнал;
  - карточка «Сопряжённые устройства» и лента «Последние события» с переходом
    в журнал; статусы из KV-кэша разбираются публичным устойчивым
    `PairedDevicesService.parseStatusCache`.
- **Экраны**: обновлены онбординг (градиентная шапка, карточки шагов),
  экран блокировки (мягкий градиентный фон и фирменный знак), навигация
  (бренд-знак в `NavigationRail`), раздел «Оформление» — живой предпросмотр
  выбранной темы и акцента.
- **Локализация**: новые строки добавлены в `translations_en.dart`,
  `translations_de.dart`, `translations_es.dart`; динамическая подпись ETA
  переводится во всех трёх словарях.
- **Тесты**: `test/v32_expressive_test.dart` — шаблоны LAN Clipboard
  (валидация, лимиты, дедупликация, повреждённый JSON, отсутствие записи в
  журнал и переносимых ключах), разбор кэша статусов устройств, виджеты
  expressive-примитивов и переводы новых строк.
- **Проверки v3.2.0:** `flutter analyze --no-pub` — 0 issues; CI: analyze,
  dependency audit, SBOM, тесты с покрытием, Android APK + apksigner,
  Windows x64; релиз v3.2.0 публикуется автоматически после зелёного CI.

## Что нового в v3.1.0 (аудит и доработка всех функций)

- **Поиск по настройкам 2.0 (Ctrl+/)**: в каталог добавлены 17 реальных разделов
  настроек (оформление и язык, сопряжение, доверенные Wi-Fi сети, биометрия/PIN,
  Recovery Key, уведомления, Autofill, конфликты, тихие часы, автоматизация,
  Wi-Fi Direct, диагностика, веб-доступ/TLS, relay, резервные копии 3-2-1,
  бэкап настроек, обновления) и инструменты (фото-бэкап, быстрая отправка,
  журнал звонков). Выбор настройки открывает вкладку «Устройства и
  безопасность» и плавно прокручивает к нужному блоку (`settingsFocusProvider`,
  якоря `_sectionKeys`).
- **Безопасность импорта**: резервные копии `.lsyncbackup` и коды шаринга Vault
  с числом итераций PBKDF2 < 100 000 теперь отклоняются (ранее допускался
  слабый порог 1000); импорт кода шаринга требует парольную фразу ≥ 8 символов;
  восстановление `.lsyncvault` учитывает итерации PBKDF2 из файла (раньше
  использовались только локальные, что ломало перенос между конфигурациями).
- **Веб-кабинет**: гостевой токен сравнивается за постоянное время
  (constant-time), JSON-тела API читаются потоково с ранним обрывом при
  превышении лимита 16 КБ (без буферизации больших тел в памяти).
- **Надёжность**: `AutoSyncCoordinator` корректно отменяет отложенный стартовый
  таймер при остановке; расширены тесты (защита импорта Vault/бэкапов,
  ограничение размера JSON в веб-API, каталог и фокус поиска настроек,
  переводы новых строк на en/de/es).
- **Локализация**: новые строки добавлены в `translations_en.dart`,
  `translations_de.dart`, `translations_es.dart`; словари de/es расширены.
- **Проверки v3.1.0:** `flutter analyze --no-pub` — 0 issues; CI: analyze,
  dependency audit, SBOM, тесты с покрытием, Android APK + apksigner,
  Windows x64; релиз v3.1.0 публикуется автоматически после зелёного CI.

## Что нового в v3.0.0 (платформа, производительность, безопасность, качество, UX)

- **Windows-интеграция**: протокол `lansync://` (Inno Setup и MSIX, плюс
  автоматическая регистрация в HKCU при первом запуске portable-сборки),
  Jump List с задачами «Синхронизировать», «Быстрая отправка», «Фото-бэкап»,
  «Открыть чат»; действия в toast-уведомлениях (`lansync://open`, кнопка
  «Открыть»); очередь `pending_actions.txt` для второго экземпляра процесса;
  `stopRing` теперь реально останавливает PowerShell-сигнал «Найти устройство»;
  разбор ссылок и действий — строгий белый список (`lib/core/utils/deep_link.dart`).
- **Android**: плитки быстрых настроек «Quick Share», «Photo Backup»,
  «Sync»; статические App Shortcuts (долгое нажатие на иконку); кнопки
  «Синхронизировать», «Чат», «Фото» в постоянном foreground-уведомлении;
  виджет главного экрана 2.0 (Открыть / Буфер / Синхр. / Отправить);
  deep links `lansync://`; проверка сертификата подписи APK перед установкой
  обновления (`MainActivity.verifyApkSignature`).
- **Производительность**: адаптивный размер чанка (`adaptiveChunkSize` /
  `adaptiveTransferChunkSize`, 64 КБ–2 МБ, ~0,5 с на чанк по измеренной
  скорости, передаётся отправителю в `file_pull`, при возобновлении `.part`
  используется базовая сетка `crypto.chunkSize`); общий пул фоновых изолятов
  (`BackgroundWorkerPool`, до 4 задач, очередь 256) для хеширования,
  блоковых хешей и gzip; zero-copy разбор кадров чанков
  (`Uint8List.sublistView`); индексы Drift v9
  (`idx_file_index_rel_cat`, `idx_file_index_state`,
  `idx_chat_messages_peer_sent`, `idx_chat_messages_group_sent`,
  `idx_sync_logs_timestamp`, `idx_transfer_history_updated`,
  `idx_transfer_history_status`); санити-бенчмарки в `test/benchmarks_v3_test.dart`.
- **Безопасность**: fuzz-тесты `test/fuzz_security_test.dart` (PathSanitizer,
  `lansync://`, Pairing QR, Quick Share QR/URI); дополнительная проверка
  подписи обновлений (APK — тот же сертификат, Windows — Authenticode,
  недействительная подпись отклоняется); `apksigner verify` в CI/релизе;
  SBOM CycloneDX 1.5 (`tool/generate_sbom.dart`) и аудит lockfile
  (`tool/dependency_audit.dart`: только pub.dev/sdk, SHA-256, без
  git/path/overrides); документация `docs/THREAT_MODEL.md` и `docs/TLS.md`,
  обновлён навык `lan-sync-security`.
- **Качество**: более 330 тестов (unit, loopback, миграции, fuzz, golden-smoke,
  бенчмарки), `flutter test --coverage` + сводка покрытия
  (`tool/coverage_summary.dart`) и артефакт `lcov.info` в CI; новые тесты
  `v3_platform_test.dart`, `fuzz_security_test.dart`,
  `benchmarks_v3_test.dart`; миграционная матрица v1/v5/v6/v7 → v9 с
  проверкой индексов.
- **UX**: скелетоны загрузки (`SkeletonBox`/`SkeletonList`) в журнале,
  фото-бэкапе и ссылках; двухпанельные раскладки для широких экранов
  (журнал: фильтры слева/результаты справа; дашборд: статус/передачи слева,
  лимиты/буфер/проводник справа); горячие клавиши `Ctrl+1…6` для переключения
  разделов (обновлена справка F1); немецкая и испанская локализация
  (`AppLanguage.de/es`, `translations_de.dart`/`translations_es.dart` с
  fallback на английский словарь и выбором языка в настройках).
- **Проверки v3.0.0:** `flutter analyze --no-pub` — 0 issues; CI: analyze,
  dependency audit, SBOM, `flutter test --coverage`, Android APK (+ apksigner)
  и Windows x64; релиз v3.0.0 публикуется автоматически после зелёного CI.

## Что нового в v2.4.0 (топ-фичи)

- **Фото-бэкап Android → ПК** (`PhotoBackupService`, `PhotoBackupDialog`): автоматическая выгрузка фото,
  скриншотов и видео в сопряжённый ПК по E2EE-каналу; условия «только при зарядке»/«только по Wi-Fi»,
  выбор целевого ПК, дедупликация по `relativePath|size|modifiedAtMs`, прогресс, сводка последнего запуска,
  журнал и ручной запуск/остановка. Конфигурация переносится (`photoBackupConfig`), состояние — локальное.
- **Быстрая отправка без сопряжения** (`QuickShareService`, `QuickShareDialog`): режим «Открыт для приёма»
  на 5 минут с PIN из 6 цифр, QR-кодом и mDNS-маячком `_lansync-share._tcp`; E2EE-сессия на одноразовом
  ключе PBKDF2-HMAC-SHA256 (120 000 итераций) + AES-256-GCM, HMAC-рукопожатие, rate-limit (5 ошибок с IP
  за 60 с, 10 на сессию), передача файлов (чанки 64 КБ, SHA-256, уникальные имена, `.part`) и текста
  с прогрессом; PIN и ключи обнуляются/уничтожаются после закрытия, авто-таймаут сессии.
- **Веб-кабинет 2.0 + PWA + TLS** (`WebAccessService`, `WebCertificate`, `web_cabinet_assets.dart`):
  дерево папок, превью изображений/текста, drag&drop нескольких файлов с прогрессом, загрузка в выбранную
  папку с защитой от path traversal, управление share-ссылками через `/api/share-links`, QR-вход
  (`/qr/<одноразовый токен>` → HttpOnly-cookie), manifest/service worker/app.js/app.css/icon.svg,
  строгий CSP и security-заголовки (nosniff, DENY, no-referrer, Permissions-Policy, HSTS при TLS),
  HTTPS с самоподписанным сертификатом EC P-256 (SAN localhost/127.0.0.1/LAN IP, переиспользование до
  300 дней, откат на HTTP при ошибке). В настройках — переключатель TLS и диалог QR-кода для входа.
- **Rules Engine 3.0** (`RulesEngine`, `RuleAutomationService`, `automation_rules_section.dart`):
  триггеры `deviceConnected`, `networkChanged`, `syncCompleted`, `cron` (5 полей: `*`, списки, диапазоны,
  шаги, воскресенье 0/7), `chatEvent` (любое/текст/вложение/голос/группа); действия `notify`, `findDevice`,
  `syncNow`, `sendChat`, `sendClipboard`, `cleanup`, `runScript` (только Windows, строго после явного
  разрешения пути в `automationApprovedScripts`, без shell-интерполяции, таймаут 60 с); cooldown,
  шаблоны v3, история до 100 записей (`automationHistory`) в редакторе, валидация cron и управление
  разрешениями скриптов. Старые правила/действия и семантика автосинхронизации сохранены.
- **Vault Pro**: шаринг одной записи по QR/коду (показ QR при экспорте, сканирование QR при импорте);
  шифрованный экспорт/импорт passkeys (`exportPasskeysEncrypted`/`importPasskeysEncrypted`: PBKDF2
  ≥100 000 + AES-256-GCM с AAD, проверка ECDSA P-256 пары и дедупликация по `credentialId`, интерфейс
  в PasskeysTab); генератор парольных фраз (256 слов, 4–16 слов, разделители, заглавные, число, энтропия)
  и сохраняемые профили генератора (`vaultGeneratorProfiles`); мастер проверки Recovery Key
  (`checkRecoveryPhrase`, шаги, подтверждение сохранения).
- **Чат 2.2: голосовой звонок по LAN поверх E2EE** (`VoiceCallService`, `CallOverlay`,
  `CallHistoryDialog`, нативный PCM-мост): сигналинг RPC `chat_call_invite/accept/reject/end`, PCM16
  16 кГц mono кадрами 40 мс через зашифрованные notifications, mute, громкая связь (Android), рингтон,
  таймер, таймаут 30 с, busy, журнал звонков (`callHistory`, до 100 записей), экран вызова
  принять/отклонить/завершить. Воспроизведение — нативный потоковый AudioTrack (Android) и WinMM
  `waveOut` (Windows) без блокировки UI; в ChatScreen — кнопки «Позвонить» и «Журнал звонков».
- **Интеграция:** `AppServices`/`main.dart` (создание, запуск, остановка сервисов), кнопки дашборда
  и команды палитры, `CallOverlay` в `LanSyncRoot`, регистрация call-RPC в `SyncEngine`, EN-словарь
  для новых строк, `basic_utils` для генерации TLS-сертификатов.
- **Проверки v2.4.0:** `flutter analyze` без замечаний, новые наборы тестов
  (`photo_backup_test.dart`, `quick_share_test.dart`, `web_access_v240_test.dart`, `rules_v3_test.dart`,
  `vault_pro_test.dart`, `voice_call_test.dart`) и CI-сборки Android APK / Windows x64 — зелёные;
  релиз v2.4.0 публикуется автоматически после зелёного CI.

## Что нового в v2.3.1 (стабилизация и дожим)

- **Офлайн-очередь удалённого проводника по устройствам** (`AppDatabase`, `SyncEngine`, `RemoteBrowserDialog`,
  `DevicesHubDialog`): очередь операций (загрузка, скачивание, mkdir, rename, delete) хранит `peerId`;
  добавлены `pendingRemoteQueueCount({peerId})`, `processRemoteQueue({peerId, includeFailed})`,
  `clearRemoteQueue({peerId})` и `getRemoteQueueEntries({status, peerId})` /
  `clearRemoteQueueEntries({peerId})` / `resetFailedRemoteQueueEntries({peerId})`. В проводнике и «Моих
  устройствах» — счётчик операций конкретного устройства, «Выполнить очередь» и очистка только его записей
  с подтверждением.
- **Точечный повтор передачи** (`TransferHistory.remoteRelativePath`, schema v8, `SyncEngine.retryTransfer`):
  для входящих передач с известным SHA-256 выполняется `downloadRemoteFile`, для исходящих с существующим
  `localPath` — `uploadFileToRemote` без полной синхронизации пира; ошибки фонового повтора пишутся в журнал.
  Миграция v8 добавляет колонку `remote_relative_path` (default `''`) с сохранением существующей истории.
- **Backpressure при паузе приёмника** (`FileTransferReceiver`, `FilePushReceiver`): буфер кадров на паузе
  ограничен 32 МБ (`maxPausedBufferBytes`/`maxPauseBufferBytes`), при переполнении приём останавливается
  понятной ошибкой «Буфер паузы переполнен — передача остановлена» вместо бесконечного накопления кадров;
  после `resume` буфер обрабатывается в исходном порядке, idle-таймер перезапускается.
- **Адаптивное сжатие и фоновые изоляты** (`transfer_tuning.dart`, `background_tasks.dart`, `CryptoService`):
  уже сжатые форматы (jpg/png/webp/heic, mp4/mkv/mov, mp3/opus/flac, zip/7z/apk/msix, docx/xlsx/pdf и др.)
  не пережимаются gzip; SHA-256 файлов ≥512 КБ, хеши блоков и сжатие/распаковка крупных чанков (≥1 МБ)
  выполняются в отдельных изолятах (`sha256FileInBackground`, `computeBlockHashesInBackground`,
  `compressChunkInBackground`, `decompressChunkInBackground`), мелкие данные обрабатываются синхронно.
- **Синхронизация групп чата** (`LanChatService`, RPC `chat_group_update`/`chat_group_leave` в `SyncEngine`):
  переименование, изменение состава и выход из группы рассылаются всем участникам (прежним и новым),
  входящие RPC валидируются (id, состав, лимит 50, отправитель гарантированно в группе) и создают системные
  сообщения «Участник покинул группу: …», «Добавлен участник: …», «Участник удалён: …»; группа без участников
  удаляется вместе с сообщениями.
- **Чат 2.2: пересылка, вложения и экспорт** (`ChatScreen`, `LanChatService.forwardMessage`,
  `buildChatTranscript`): кнопки «Переслать» (в личный чат или группу), «Сохранить вложение» (в «Загрузки»/
  «Документы» с уникальным именем) и «Открыть вложение» (Windows — проводник, Android — сохранение),
  экспорт переписки в диалог с копированием в буфер или сохранением `.txt` (UTF-8); пересылка вложений
  использует зашифрованную загрузку и не переносит reply/reaction.
- **Планировщик резервного копирования** (`BackupSchedulerService`, `BackupScheduleSection`): расписание
  по дням недели и времени, парольная фраза в `SecretStore` (`backup.passphrase.v1`, не логируется,
  переносится только расписание), напоминание о копии старше 7 дней (не чаще раза в день), фоновый `tick()`
  в обслуживании приложения; ошибки пишутся в журнал без раскрытия фразы.
- **Проверка восстановления и статус 3-2-1** (`BackupService.verifyBackup`, `storageStatus`,
  `BackupVerifyResult`, `BackupStorageStatus`): мастер расшифровывает выбранный `.lsyncbackup` и показывает
  устройство, дату, версию формата и счётчики таблиц/строк/Vault-секретов, ничего не записывая в БД;
  карточка «Хранилища 3-2-1» показывает по каждому из трёх хранилищ путь, наличие копий, свежесть,
  «Настроено X из 3» и «Исправно Y из 3» в режиме только чтения.
- **Устройства и безопасность (v2.3.1)**:
  - **кэш статусов устройств** (`KvKeys.deviceStatusCache`, `PairedDevicesService.cachedStatusFor`):
    последние ответы `device_status` сохраняются (до 100 записей, с временем), показываются в «Моих
    устройствах» как «Последние данные: …», а при недоступности устройства остаётся кэш с пометкой;
  - **per-device переопределения правил** (`DeviceSyncOverrides`, `KvKeys.deviceSyncOverrides`, журнал
    «Правила синхронизации» в карточке устройства): включение категории и направление синхронизации
    настраиваются отдельно для каждого устройства поверх глобальных правил, применяются в движке
    (`_rulesForPeer`) для синхронизации файлов, Vault/контактов, манифестов и удалённых операций;
    `deviceSyncOverrides` входит в переносимые настройки;
  - **Vault TOTP + HIBP**: `buildAutofillPayload` подбирает подходящий TOTP-код (по issuer/account/host)
    и передаёт его в Android `LanAutofillService` для заполнения OTP-полей; карточка «Здоровье» показывает
    находки HIBP (чип «Утечки (HIBP): N», бейдж «Найден в утечках», приоритетные подсказки).
- **Рефакторинг без изменения поведения:** `devices_security_screen.dart` (3382 → 2023 строки) и
  `passwords_contacts_screen.dart` (4082 → 117 строк) разбиты на part-файлы (`devices_security_*`,
  `vault_passwords_tab.dart`, `vault_totp_tab.dart`, `vault_contacts_tab.dart`, `vault_edit_dialogs.dart`);
  перед разбиением добавлены characterization-тесты.
- **Тесты:** `remote_queue_retry_test.dart`, `compression_isolate_test.dart`, `device_overrides_test.dart`,
  `chat_groups_sync_test.dart`, `chat_export_test.dart`, `backup_scheduler_test.dart`,
  `devices_hub_v231_test.dart`, `vault_totp_autofill_test.dart`, `devices_security_characterization_test.dart`,
  `vault_screen_characterization_test.dart`; `migrations_test.dart` обновлён под v8 (+ тест v7 → v8).
- **Проверки v2.3.1:** `flutter analyze` без замечаний, все тесты и CI-сборки Android APK и Windows x64 —
  зелёные; релиз v2.3.1 публикуется автоматически после зелёного CI.

## Что нового в v2.3.0

- **«Мои устройства» 2.0** (`DevicesHubDialog`, `PairedDevicesService`, `PairedDevices.lastSyncAt`):
  хаб всех сопряжённых устройств — статус «В сети / Не в сети», платформа, IP и порт, последняя синхронизация,
  заряд батареи, свободное место и версия (по `device_status`). Действия на карточке: синхронизировать, открыть
  удалённый проводник для выбранного устройства (`RemoteBrowserDialog(peerId:, peerName:)`), перейти в чат,
  отправить файл (с прогрессом `uploadFileToRemote(peerId:)`), «Найти устройство» (звонок), переименовать,
  отвязать (с подтверждением, отключением соединения и записью в журнал). Движок обновляет `lastSyncAt` после
  успешного прохода синхронизации; хаб доступен с дашборда и из палитры `Ctrl+K`.
- **Центр передач 2.0** (`TransferHistory`, schema v7, `TransferControl`, `SyncEngine`):
  кооперативные пауза/возобновление и отмена для активных передач (в отправителе, приёмнике и push-приёмнике),
  повтор для failed/cancelled, открытие файла/папки в проводнике (Windows) или копирование пути, подробности
  записи (направление, пир, SHA-256, путь, скорость, ETA, ошибка). История передач сохраняется в БД
  (`transfer_history`, retention 150, очистка завершённых и всей истории), при перезапуске активные записи
  помечаются прерванными. В UI: фильтры (Все / Активные / Завершённые / Ошибки / Отменённые), адаптивный
  диалог, подтверждения отмены/очистки, блокировка повторных нажатий.
- **Группы чата 2.0** (`LanChatService`, `ChatScreen`): редактирование названия и состава участников
  (`updateGroup`, `renameGroup`), «покинуть группу» (`leaveGroup`), валидация (имя ≤ 80, 1–50 участников,
  уникальные id), системные сообщения в чате (`kind: system`) о переименовании/добавлении/удалении участников,
  диалог «Управление группой» со списком сопряжённых устройств; групповой индикатор набора `chat_typing`
  рассылается всем участникам (`sendTyping(..., groupId:)`) с отдельным троттлингом на группу и личный чат.
- **Диагностика и здоровье 2.0** (`HealthCheckService`, `HealthCheckReport`, `DiagnosticsDialog`):
  единая проверка из 8 блоков — шифрование БД (SQLCipher), самовосстановление, все пункты сетевой диагностики,
  сопряжённые устройства, свежесть резервной копии 3-2-1, Vault (слабые/повторные пароли), свободное место,
  версия и канал обновлений. Диалог показывает статусы/подсказки, умеет «Повторить», запустить
  самовосстановление (с записью в журнал) и скопировать текстовый отчёт; сервис доступен как
  `AppServices.healthCheck`.
- **Vault: здоровье и TOTP QR** (`PasswordHealthIssue`, `PasswordHealthCard`, `_TotpTab`):
  аудит показывает устаревшие записи (>365 дн.), раскрываемый список проблемных записей с причиной
  (пустой/слабый/повторяется/устарел) и кнопкой «Открыть» прямо в редакторе записи; добавлено сканирование
  QR-кодов `otpauth://` камерой (Android/iOS через `mobile_scanner`) с re-auth и обработкой ошибок.
  Проверены таймер обновления TOTP-кодов и автоочистка буфера (`copySecret`), добавлены тесты.
- **UX, навигация, доступность:** мобильная нижняя панель — 5 слотов (Дашборд, Категории, Пароли, Чат, «Ещё»)
  с нижним листом «Ещё разделы и инструменты» (Устройства, Журнал, Мои устройства, Диагностика, Ссылки,
  Поиск по настройкам, Горячие клавиши); справка горячих клавиш `HotkeysHelpDialog` (`F1`), «Поиск по
  настройкам и действиям» (`Ctrl+/`) с переходами по разделам (Vault — через re-auth) и запуском действий,
  новые пункты палитры и кнопки на дашборде; tooltip'ы новых элементов переведены через `context.tr`.
- **Стабилизация:** `sync_engine.dart` разбит на part-файлы с расширениями (`sync_engine_rpc.dart`,
  `sync_engine_remote.dart`, `sync_engine_trash.dart`, `sync_engine_share.dart`) без изменения поведения;
  добавлены тесты миграций схемы v1→v7, v5→v7, v6→v7 и widget-тесты новых диалогов/плиток; полный EN-словарь
  для всех новых строк и динамических шаблонов.
- **Тесты:** 185 тестов (добавлены `transfer_center_test.dart`, `transfer_center_ui_test.dart`,
  `chat_groups_test.dart`, `paired_devices_test.dart`, `diagnostics_health_test.dart`,
  `vault_health_totp_test.dart`, `migrations_test.dart`, `widgets_v230_test.dart`).
- **Проверки v2.3.0:** `flutter analyze` без замечаний, 185 тестов, CI-сборки Android APK и Windows x64 — зелёные;
  релиз v2.3.0 публикуется автоматически после зелёного CI.

## Автоматический релиз v2.2.1

- **Новая сборка появляется в GitHub Releases автоматически после завершения задания/команды `/max`:**
  - workflow `.github/workflows/auto-release.yml` (`Auto-release on green main`) срабатывает после успешного
    `Build Android & Windows` на `main`, читает версию из `pubspec.yaml`, создаёт тег `vX.Y.Z` на проверенном
    коммите (если его ещё нет) и запускает `Release (Android + Windows auto-update)` через `workflow_dispatch`;
  - `release.yml` теперь поддерживает `workflow_dispatch` (запуск с `ref = vX.Y.Z`) помимо push тега `v*`;
  - команда `/max` и навык `lan-sync-release` обновлены: версия поднимается в каждом задании, релиз обязателен
    (если явно не указано «без релиза»), итог — тег и 8 ассетов в GitHub Releases;
  - если версия не изменилась (тег уже есть) — auto-release ничего не делает; если основной CI упал или отменён —
    релиз не создаётся, пока коммит не станет зелёным.
- **Проверки v2.2.1:** `flutter analyze` без замечаний, 125 тестов, CI-сборки Android APK и Windows x64, релиз
  v2.2.1 создан автоматически (тег поставлен workflow, не вручную).

## Что нового в v2.2.0

- **Временные ссылки для скачивания** (`ShareLinkService`, `WebAccessService` → `/s/<token>`, `ShareLinksDialog`):
  одноразовые и многоразовые ссылки на файлы из индекса синхронизации со сроком действия 5 минут / 1 час /
  24 часа / 7 дней (от 1 минуты до 30 дней) и лимитом скачиваний 1 / 3 / без ограничения; QR-код и копирование
  ссылки, отзыв одной или всех ссылок. Маршрут `/s/<token>` работает без постоянного токена веб-доступа,
  отдаёт только выбранный файл потоком с `Content-Disposition: attachment` и заголовками безопасности
  (`nosniff`, `no-referrer`, `no-store`), учитывает rate-limit по IP, `HEAD` не расходует лимит скачиваний,
  а после истечения/отзыва/исчерпания лимита возвращает понятную HTML-страницу (410/404). Токен ссылки
  (32 hex, `Random.secure`) не логируется и не входит в экспорт настроек; список хранится в `KvKeys.shareLinks`.
  Диалог доступен с дашборда и из командной палитры `Ctrl+K`.
- **Управление устройством** (`DeviceControlService`, `DeviceControlDialog`, RPC `device_status` и `device_find`):
  статус сопряжённого устройства по E2EE-каналу (имя, платформа, заряд и зарядка, свободное место, версия),
  карточка текущего устройства и кнопка «Обновить статус». Команда «Найти устройство» запускает громкий сигнал
  с вибрацией на Android (`RingtoneManager` + `VibrationEffect`, тост, автостоп через 10 с) и звуковой сигнал
  с уведомлением на Windows; «Остановить сигнал» снимает его досрочно. Защита от злоупотреблений: проверка
  `remoteDeviceId`, cooldown 15 с на пира, ограничение длительности 3–30 с. Кнопки — на дашборде и в палитре.
- **Чат 2.1** (`LanChatService`, `ChatScreen`, схема Drift v6):
  - _Редактирование сообщений_: исходящие текстовые сообщения можно изменить (RPC `chat_edit`), на обоих
    устройствах и у участников групп сохраняется новый текст и `editedAt` (пометка «изменено» в пузыре);
    входящие правки проверяют владельца/участника беседы, запрещены для входящих, голосовых и вложений.
  - _Индикатор набора_: RPC `chat_typing` с троттлингом (2 с) и автоистечением (5 с) — в шапке чата
    показывается «Имя печатает…» для собеседника или участников группы.
- **Навигация и локализация:** новые действия в командной палитре («Ссылки для скачивания», «Найти устройство»),
  кнопки в обзорной карточке дашборда, английские переводы всех новых строк и динамических шаблонов.
- **Миграции БД:** `schemaVersion` 6 — колонка `chat_messages.edited_at` (nullable) с безопасной миграцией
  с версий 2–5; `app_database.g.dart` перегенерирован.
- **Тесты:** новые наборы `test/share_links_test.dart` (сервис ссылок + loopback HTTP: `/s/<token>`, лимиты,
  HEAD, отзыв, 410/404/429), `test/device_control_test.dart` (статус, cooldown, loopback RPC) и
  `test/chat_edit_typing_test.dart` (редактирование личных/групповых сообщений, typing, негативные сценарии).
- **Проверки v2.2.0:** `flutter analyze` без замечаний, 125 тестов, CI-сборки Android APK и Windows x64 — зелёные.

## Что нового в v2.1.0

- **Командная палитра `Ctrl+K`:** единый поиск и быстрые действия — переход по разделам (Vault с повторной
  аутентификацией), запуск синхронизации, пауза, блокировка, экспорт диагностики, резервная копия и правила;
  глобальный поиск по файлам, записям Vault, контактам, сообщениям чата и журналу (`GlobalSearchService`) с
  клавиатурной навигацией ↑↓/Enter/Esc и копированием найденного. Кнопки поиска добавлены в боковую панель
  и верхнюю панель, горячие клавиши `Ctrl+R` / `Ctrl+P` / `Ctrl+L` работают во всём приложении.
- **Обзорная панель дашборда:** карточка со сводкой (проиндексированные файлы, сопряжённые устройства, записи
  Vault, давность последней резервной копии), быстрые действия и подсказки горячих клавиш.
- **Журнал:** поиск по записям, человекочитаемые направления операций, состояния загрузки/ошибки с кнопкой
  «Повторить», защита от повторного запуска экспорта/очистки, подтверждение и обработка ошибок очистки.
- **Оформление и локализация:** обновлённая тема Material 3 (`LanSyncStatusColors` для статусов, типографика,
  темы компонентов), расширенный английский перевод (сотни статических и динамических строк, единицы измерения
  и длительности) и тесты локализации.
- **Навигация:** вкладки сохраняют состояние при переключении (ленивый `IndexedStack`), защита от повторного
  запроса повторной аутентификации, корректные tooltip-переводы.

### Безопасность и надёжность v2.1.0

- **Vault RPC:** снимки `vault_snapshot`/`vault_apply` и контакты подчиняются правилам синхронизации; входящие
  снимки проверяются на расшифровываемость переданным мастер-ключом до слияния; при `canReceive=false`
  устройство только отправляет свой снимок и не запрашивает чужие данные.
- **Приём файлов от пира:** правила и лимит `maxReceiveFileSizeMb` применяются к удалённой загрузке и
  вложениям чата (до 200 МБ), недопустимые `deltaBlockSize`/`deltaHashes` игнорируются (полная передача),
  активные загрузки привязаны к соединению и очищаются при обрыве, push-приёмник использует idle-таймаут и
  удаляет `.part` при ошибке.
- **Обновления:** манифест без корректного SHA-256 (64 hex) отклоняется, размер и хеш скачанного файла
  сверяются с манифестом.
- **Самовосстановление:** сверка индекса не помечает файлы удалёнными при недоступной корневой папке,
  недоступных каталогах или массовой недоступности файлов.
- **Резервные копии:** в зашифрованный снимок входит ключевой материал Vault (мастер-ключ и обёртка Recovery
  Key), восстановление на новом устройстве возвращает доступ к паролям; имена колонок проверяются по
  `PRAGMA table_info`, два бэкапа в одну секунду получают уникальные имена.
- **Веб-доступ:** ограничение попыток подбора токена (429 после 8 ошибок за минуту), потоковая запись
  загрузок до 300 МБ без буферизации в RAM.
- **Мост Vault:** сравнение токена за постоянное время, проверка домена у `/api/password`, CORS только для
  расширений браузера (`chrome-extension://` и др.), обновлённое расширение передаёт домен страницы.
- **Чат, relay, настройки, уведомления:** входящие реакции/удаления/правки проверяют принадлежность сообщения
  устройству или группе; гонка `stop()/start()` relay-туннеля устранена (поколения циклов); в переносимые
  настройки добавлены `updateChannel`, `chatGroups`, `relayUrl`, `relayEnabled` с тестами; текст уведомлений
  больше не сохраняется в журнале.
- **UI-устойчивость:** маскирование токенов веб-доступа и моста Vault (показ/скрытие, копирование),
  адаптивный удалённый проводник на узких экранах Android, защиты `mounted`, увеличенные тач-таргеты и
  обработка ошибок в чате и журнале.
- **Проверки v2.1.0:** `flutter analyze` без замечаний, более 100 тестов (включая новый
  `test/security_hardening_test.dart`, глобальный поиск, тему и локализацию), CI-сборки Android APK и
  Windows x64.

## Исправления и улучшения v2.0.1

- **Rules Engine 2.0:** поддержка нескольких glob-масок через запятую в одном фильтре
  (шаблон установщиков теперь `*.exe, *.msi, *.apk`), проверка обязательных условий и диапазона
  размеров в редакторе правил.
- **Быстрый транспорт:** исправлен расчёт прогресса дельта-передачи — переиспользованные блоки
  сразу учитываются в прогрессе, без скачка к 100% на старте.
- **Удалённый проводник 2.0:** кнопка «Выполнить сейчас» в офлайн-очереди сбрасывает неудачные
  операции в ожидание и повторяет их (`resetFailedRemoteQueueEntries`, `processRemoteQueue(includeFailed: true)`).
- **LAN-чат:** групповые сообщения из офлайн-очереди отправляются при появлении связи даже без
  прямого соединения; отсутствующее вложение помечается ошибкой, а не отправляется молча.
- **Vault 3.0:** в диалоге моста автозаполнения показывается корректный базовый URL без `/api`;
  ответы моста отдаются с `Cache-Control: no-store`.
- **Бэкапы 3-2-1:** одинаковые папки назначения (второе и внешнее хранилище) больше не создают
  дублирующиеся копии.
- **SQLCipher:** зашифрованная копия проверяется ключом до замены файла, временная открытая копия
  затирается при невозможности удаления, предусмотрено восстановление после аварийной миграции.
- **Уведомления:** история зеркалированных уведомлений автоматически обрезается до 300 последних.
- **Relay:** URL проверяется до сохранения настроек (`ws://` / `wss://` и непустой хост).
- **Тесты:** добавлены проверки миграции SQLCipher, дедупликации бэкапов, офлайн-групповых
  сообщений, повтора очереди, нескольких масок правил и очистки истории уведомлений.
- **Проверки v2.0.1:** `flutter analyze` без замечаний, 62 теста, CI-сборки Android APK и Windows x64 — зелёные.

## Возможности v2.0.0 (все 10 крупных направлений)

- **1. Rules Engine 2.0** (`lib/core/rules/rules_engine.dart`, `ui/settings/automation_rules_section.dart`):
  правила расписания (дни недели + окно времени, включая переход через полночь), сетевые условия
  (только доверенные сети, маска SSID), ограничения по устройствам (маска имени/платформа), фильтры файлов
  (категория, glob-маска имени/пути, диапазон размера) с действиями «отложить», «разрешить», «пропускать».
  Готовые шаблоны, включение/выключение и собственный редактор правил. Расписание/сеть блокируют только
  автосинхронизацию, фильтры и устройства применяются при приёме манифеста.
- **2. Машина времени** (`ui/settings/trash_dialog.dart`, `.lansync_trash`): группировка версий по исходному
  пути, предпросмотр изображений и текста выбранной версии, восстановление на исходное место, настройка
  срока хранения (7/14/30/60/90 дней) с немедленной очисткой старых версий.
- **3. Удалённый доступ вне LAN**: веб-кабинет (`WebAccessService`, токен в ссылке, список/скачивание/загрузка
  в корневую папку) + relay-туннель (`RelayTunnelService`, `tool/relay_server.dart`): устройства сводятся
  через WebSocket-relay по паре deviceId, поверх канала поднимается полноценное E2EE-соединение; relay не
  видит открытый трафик. Раздел «Удалённый доступ вне LAN» в настройках.
- **4. Vault 3.0** (`PasswordVaultService`, вкладки Passkeys/Заметки, `VaultBridgeService`, `browser_extension/`):
  passkeys (ECDSA P-256, приватный ключ шифруется AES-256-GCM, подпись challenge, публичный дескриптор),
  защищённые заметки с зашифрованными вложениями, шифрованный шаринг записей (PBKDF2 + AES-256-GCM),
  локальный HTTP-мост 127.0.0.1:48731 с токеном для автозаполнения в браузере (готовое расширение
  Chrome/Edge/Firefox в `browser_extension/`), фоновый мониторинг утечек HIBP (не чаще раза в 24 ч) с
  сохранением находок и журналом.
- **5. Гостевой режим «Отправить рядом»**: временная сессия на 5 минут с одноразовым 6-значным кодом и QR-кодом;
  гость открывает страницу в браузере и загружает файлы без сопряжения, файлы сохраняются в
  `Загрузки/LAN Sync Guest`.
- **6. Центр общения и уведомлений 2.0** (`LanChatService`, `chat_screen.dart`, `NotificationMirrorService`):
  личные и групповые чаты (рассылка участникам по E2EE), ответы с цитатой, реакции-эмодзи, голосовые
  сообщения (запись через `record`, воспроизведение через `audioplayers`), статусы присутствия (На связи /
  Занят / Не беспокоить + текст), поиск по сообщениям/вложениям, статусы «Доставлено/Прочитано», удаление
  сообщений на обоих устройствах; история зеркалированных уведомлений с поиском и **ответом с ПК** через
  RemoteInput исходного приложения на Android (`notification_reply` → `NotificationListenerService.sendReply`).
- **7. Глубокая интеграция с ОС**: drag-and-drop файлов в окно (`desktop_drop` → `handleSharedFiles`),
  ярлык в меню «Отправить» (SendTo) + контекстное меню Проводника в установщике и скрипте, CLI `--send`,
  прогресс передачи в подсказке трея Windows, плитка быстрых настроек Android «LAN Sync Clipboard»
  (`LanQuickTileService`), виджет главного экрана Android (`LanSyncWidgetProvider`), Share-меню Android.
- **8. Удалённый проводник 2.0** (`remote_browser_dialog.dart`, RPC `remote_list`/`remote_mkdir`/`remote_rename`/
  `remote_delete`): дерево папок с «хлебными крошками» и поиском, создание папок, переименование и удаление
  файлов на устройстве (на ПК — в корзину версий), предпросмотр изображений с масштабированием, текста, аудио
  и видео, офлайн-очередь операций в Drift с автоматическим выполнением при появлении связи.
- **9. Быстрый транспорт** (`file_transfer.dart`, `transfer_tuning.dart`): дельта-синхронизация блоками
  256 КБ (переиспользование совпадающих блоков), gzip-сжатие чанков (только при реальном выигрыше),
  параллельные потоки (1–4 в зависимости от профиля), докачка `.part` после обрыва/убийства процесса,
  профили скорости «Экономия/Баланс/Максимум», график скорости и ETA в центре передач.
- **10. Надёжность и доверие**: SQLCipher для БД (см. стек), аудит безопасности с оценкой 0–100 и
  рекомендациями, резервные копии 3-2-1 (основное + второе + внешнее хранилище, парольная фраза
  PBKDF2 + AES-256-GCM, ротация, восстановление), самовосстановление (целостность БД, сверка индекса с
  диском, осиротевшие вложения, устаревшие `.part`), opt-in локальные отчёты о сбоях с экспортом, канал
  обновлений beta и откат на предыдущую версию.
- **Проверки v2.0.0:** `flutter analyze` без замечаний, 60 тестов (включая loopback-тесты дельта-синхронизации,
  relay, чата 2.0, проводника 2.0 и веб-доступа), CI-сборки Android APK и Windows x64 — зелёные.

## Автообновление без переустановки (Android и Windows)

### Если установщик Windows блокирует установку

- **SmartScreen «Windows защитила ваш компьютер» / Unknown Publisher**:
  установщик без Authenticode-подписи получает предупреждение. Нажмите
  «Подробнее» → «Выполнить всё равно». Для подписанных сборок задайте секреты
  репозитория `WINDOWS_CERT_PFX_BASE64` и `WINDOWS_CERT_PASSWORD` — release.yml
  подпишет `lan_sync.exe`, `lan-sync-setup-x64.exe` и MSIX, а шаг
  «Verify Windows signatures» проверит подпись. Сертификат должен быть выпущен
  доверенным УЦ (или установлен в «Доверенные корневые центры» на ПК).
- **Mark-of-the-Web** (файл скачан из интернета): в PowerShell выполните
  `Unblock-File .\lan-sync-setup-x64.exe` или в свойствах файла отметьте
  «Разблокировать».
- **Приложение уже запущено / свёрнуто в трей**: установщик сам завершает
  `lan_sync.exe` (мягко, затем принудительно) перед установкой и удалением;
  можно также закрыть LAN Sync через контекстное меню трея → «Выход».
- **Права и каталог**: установка идёт per-user в
  `%LOCALAPPDATA%\Programs\LAN Sync` (`PrivilegesRequired=lowest`), права
  администратора не нужны; не устанавливайте portable ZIP в Program Files.
- **Диагностика**: установщик пишет лог (`SetupLogging=yes`) в
  `%TEMP%\Setup Log*.txt`; проверьте там причину ошибки (занятый файл,
  антивирус, нехватка места). Для MSIX требуется доверенный сертификат
  Publisher и включённый sideloading; portable ZIP не требует установки.
- **Антивирус/Defender**: при ложном срабатывании добавьте папку установки в
  исключения или используйте подписанную сборку.

В приложении встроена система обновлений `UpdateService` (`lib/core/updates/update_service.dart`):

- **Источник** — GitHub Releases репозитория `thodstein/lan-sync`: манифест `lan-sync-update.json`
  (версия, номер сборки, заметки, SHA-256 и размеры ассетов), universal и per-ABI APK (`lan-sync-android-*.apk`),
  `lan-sync-windows-x64.zip` и установщик `lan-sync-setup-x64.exe`. Если GitHub недоступен, манифест и файлы
  автоматически запрашиваются через проверенные зеркала (`UpdateService.defaultMirrorPrefixes`: `gh-proxy.com`,
  `gh-proxy.org`, `gh-proxy.cc`, `xsadwsd.kdns.fr`, `tvv.tw`, `cdn.gh-proxy.org`); GitHub API (beta, откат) также
  поддерживает зеркальный fallback. Зеркала проверены вручную: манифест и HTTP Range 206 на APK.
- **Подпись манифеста** — `lan-sync-update.json` подписывается Ed25519 ключом из секрета GitHub Actions
  `UPDATE_MANIFEST_PRIVATE_KEY` (`tool/sign_update_manifest.dart`), приложение проверяет подпись встроенным
  публичным ключом (`lib/core/updates/update_manifest.dart`). Манифест с зеркала обязан быть подписан; старые
  неподписанные манифесты принимаются только напрямую с `github.com`.
- **Выбор ассета Android** — на arm64/arm/x86_64 устройствах скачивается APK под текущий ABI, если он есть в манифесте;
  иначе используется universal APK. Докачка прерванной загрузки поддерживается через HTTP Range (`Range: bytes=N-`).
- **Проверка и автообновление** — автоматически при запуске (не чаще раза в 6 часов, переключатель в «Устройства и
  безопасность» → «Обновления приложения»), вручную кнопкой «Проверить обновления», из баннера на дашборде или кнопкой
  **«Автообновление»** (плитка на дашборде, иконка в AppBar/NavigationRail, кнопка в разделе обновлений): поиск →
  загрузка с проверкой SHA-256 → подтверждение установки (`UpdateService.autoUpdate()`).
- **Загрузка** — с прогрессом в UI, во временный `.part`, затем проверка размера и SHA-256 и атомарная замена файла в
  `ApplicationSupportDirectory/updates/`; при ошибке источника автоматически пробуются зеркала.
- **Установка Android** — `MainActivity.installApk` через `FileProvider` и системный установщик
  (`ACTION_VIEW` + `REQUEST_INSTALL_PACKAGES`). APK ставится поверх текущей версии; при первом запуске Android один раз
  запросит разрешение «Установка неизвестных приложений» для LAN Sync.
- **Установка Windows** — приложение запускает PowerShell-скрипт самообновления и закрывается; скрипт ждёт выхода
  процесса, распаковывает `lan-sync-windows-x64.zip`, заменяет файлы в папке установки через `robocopy` и перезапускает
  `lan_sync.exe`. Работает для portable-сборки и установки из `lan-sync-setup-x64.exe` (каталог в `%LOCALAPPDATA%`,
  права на запись есть); для Program Files требуются права администратора.
- **Установщик Windows** — `lan-sync-setup-x64.exe` (Inno Setup, per-user установка, ярлыки, опциональный автозапуск
  `--autostart` в трей) и **MSIX** `lan-sync-windows-x64.msix` (собирается `scripts/build_msix.ps1` через MakeAppx).
  Сборка выполняется в `release.yml`; при наличии секретов `WINDOWS_CERT_PFX_BASE64` и `WINDOWS_CERT_PASSWORD`
  `lan_sync.exe`, установщик и MSIX подписываются Authenticode (SHA-256 + timestamp), а Publisher MSIX берётся из
  Subject сертификата.
- **Данные сохраняются** — SQLite-БД, настройки, ключи в защищённом хранилище ОС, Vault, контакты и сопряжения лежат
  отдельно от файлов приложения и при обновлении не затрагиваются; переустанавливать или удалять приложение не нужно.
- Для совместимости обновлений Android APK должен быть подписан **одним и тем же** ключом: release-workflow требует
  секреты `ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`.
  Для подписи манифеста обновлений (зеркала) требуется секрет `UPDATE_MANIFEST_PRIVATE_KEY` (base64 32-байтного
  Ed25519 seed); публичный ключ встроен в `lib/core/updates/update_manifest.dart`. Порядок ротации ключа и работа
  зеркал/пользовательского HTTPS-зеркала описаны в `docs/UPDATES.md`.
- **Relay вне LAN**: `tool/relay_server.dart` запускается локально (`dart run tool/relay_server.dart`) или в Docker
  (`deploy/relay/Dockerfile` + nginx/Caddy TLS); инструкция — `docs/RELAY.md`.
- **Локальная проверка**: `tool/dev_check.ps1` запускает форматирование, `flutter analyze --no-pub` и (при наличии
  MSVC) тесты; без Visual Studio Build Tools тесты и сборки проверяются в CI.

### Как выпустить обновление

1. Поднимите версию и номер сборки в `pubspec.yaml` (например, `2.2.0+15` → `2.2.1+16`), обновите `AppVersion` и `installer/lan_sync.iss`, закоммитьте и запушьте в `main` (команда `/max` делает это автоматически).
2. Дождитесь зелёного CI `Build Android & Windows`. После него workflow `Auto-release on green main` сам создаст тег `v2.2.1` на проверенном коммите и запустит `release.yml` (вручную: `git tag v2.2.1 && git push origin v2.2.1`).
3. Workflow `.github/workflows/release.yml` соберёт подписанные universal и per-ABI APK, Windows ZIP и установщик
   Inno Setup, сформирует `lan-sync-update.json` с SHA-256 и размерами ассетов, подпишет манифест Ed25519
   (`UPDATE_MANIFEST_PRIVATE_KEY`) и опубликует GitHub Release (помеченный как latest).
4. Установленные приложения при следующем запуске, по кнопке «Автообновление» (дашборд/AppBar/настройки) или
   «Проверить обновления» увидят новую сборку, скачают её (с автоматическим fallback на зеркала `gh-proxy.com`,
   `gh-proxy.org` и др. и проверкой подписи манифеста + SHA-256) и предложат установить поверх текущей — без
   переустановки и удаления.

## CI: сборка Android и Windows в GitHub Actions

Workflow `.github/workflows/build.yml` запускается на `push` в `main`, `pull_request` и вручную (`workflow_dispatch`):

- **Analyze & tests (Windows)** — `flutter pub get`, `dart run build_runner build --delete-conflicting-outputs`,
  `flutter analyze`, `flutter test`;
- **Android APK (release)** — JDK 17 + Flutter 3.50.3, `flutter build apk --release --split-per-abi`, артефакт
  `lan-sync-android-apk` (APK для каждой ABI);
- **Windows x64 (release)** — `flutter build windows --release`, упаковка в `lan-sync-windows-x64.zip`, артефакт
  `lan-sync-windows-x64`.

Релизный workflow `.github/workflows/release.yml` запускается на теги `v*` и по `workflow_dispatch` с `ref = vX.Y.Z`:
проверяет соответствие тега версии в `pubspec.yaml`, собирает подписанный универсальный APK (`lan-sync-android-universal.apk`) и Windows ZIP
(`lan-sync-windows-x64.zip`) с `--dart-define=APP_VERSION/APP_BUILD`, формирует `lan-sync-update.json` с SHA-256 и
публикует GitHub Release. Для подписи используется тот же стабильный keystore из секретов репозитория.

Без дополнительных настроек release-APK подписывается debug-ключом (готов к тестовой установке). Для подписи
боевым ключом добавьте секреты репозитория `ANDROID_KEYSTORE_BASE64` (base64 от `.jks`), `ANDROID_KEYSTORE_PASSWORD`,
`ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD` — workflow создаст `android/key.properties` и подключит release signing config.
Локально можно положить `android/key.properties` (`storeFile=upload-keystore.jks`, `storePassword`, `keyAlias`,
`keyPassword`) и `android/app/upload-keystore.jks`.

## Сборка и запуск

Требуется Flutter 3.50.3 (Dart 3.14.3) и соответствующие toolchain: Android SDK 35+ и JDK 17 для APK,
Visual Studio 2022 с «Desktop development with C++» для Windows.

```powershell
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter analyze
flutter test
```

### Android (APK)

```powershell
flutter build apk --release --split-per-abi
# AAB для Google Play:
flutter build appbundle --release
```

Готовые APK: `build\app\outputs\flutter-apk\app-arm64-v8a-release.apk` и др. Для подписи release создайте
`android\key.properties` и keystore (в `android/app/build.gradle.kts` замените `signingConfig` на release).

### Windows (EXE / MSIX)

```powershell
flutter build windows --release
# Результат: build\windows\x64\runner\Release\lan_sync.exe (рядом — DLL и папка data)
```

Для установочного пакета MSIX добавьте, например, пакет `msix` в dev-зависимости, настройте `msix_config`
в `pubspec.yaml` и выполните `dart run msix:create` (укажите сертификат подписи).

### Брандмауэр Windows (обязательно для ПК)

Запустите PowerShell от имени администратора:

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\setup_windows_firewall.ps1
```

Скрипт создаёт входящие правила **только для профиля Private**: `LAN Sync (TCP 48720)` и `LAN Sync mDNS
(UDP 5353)`. Удалить правила: `.\scripts\setup_windows_firewall.ps1 -Remove`.

## Первый запуск

1. **PIN-код.** При первом запуске задайте резервный PIN (4–8 цифр) — он хранится только как Argon2id-хеш.
   Далее вход выполняется по биометрии (BiometricPrompt / Windows Hello) или PIN; экран блокировки и раздел
   «Пароли» защищены `FLAG_SECURE` на Android.
2. **Разрешения Android.** «Устройства и безопасность» → «Мастер разрешений Android»: уведомления,
   местоположение (SSID), контакты, камера, фото/видео, `MANAGE_EXTERNAL_STORAGE`, игнорирование оптимизации
   батареи. Фоновая служба `dataSync` запускается при старте приложения.
3. **Сопряжение.** На ПК откройте «Устройства и безопасность» → «Создать QR-код и 6-значный код» (действует
   2 минуты). На Android нажмите «Сканировать QR-код на ПК» (или введите IP/порт ПК и 6-значный код).
   Устройства сохранят ключи Ed25519 (TOFU). Для ручного подключения используйте «Подключить ПК по IP вручную».
4. **Категории и папки.** Выберите корневую папку ПК, режим «По умолчанию (Всё)» или «Выборочно», включите
   категории, направления (→, ←, ↔), при необходимости «Синхронизировать удаления», Ignore-шаблоны, пороги
   заряда/диска, лимит скорости, срок корзины и автоочистку буфера.
5. **Пароли (Vault).** В разделе «Пароли и контакты» создайте Vault, сохраните и подтвердите Recovery Key
   (25 слов). Поддерживаются добавление/редактирование/копирование с автоочисткой, импорт/экспорт CSV и
   `.lsyncvault`, восстановление по Recovery Key.
6. **Синхронизация.** «Синхронизировать сейчас» на дашборде или автоматически: при доверенной сети и
   обнаружении сопряжённого устройства (mDNS либо fallback по последнему IP) запускается дельта-синхронизация.
   Прогресс, скорость, ограничения и история — на дашборде и в журнале.

## Безопасность

- Весь трафик LAN строго E2EE: рукопожатие Ed25519 + X25519 (эфемерный и статический DH), AES-256-GCM для
  каждого JSON-кадра и каждого чанка; подключения без сопряжённого `deviceId` отклоняются.
- Мастер-ключи, seed устройства, PIN-хеш, обёртка Vault и мастер-ключ Vault хранятся только в
  `flutter_secure_storage` (Android Keystore / Windows Credential Manager); открытые пароли и мастер-ключи
  не записываются на диск и не передаются в открытом виде.
- Сопряжение: QR содержит временный токен и публичный ключ; проверка взаимной подписи с nonce исключает
  подмену; ручной код действует 2 минуты и одноразовый.
- На Android `FLAG_SECURE` включён на экране блокировки и в разделе «Пароли», дополнительно отключаются
  превью в недавних задачах (API 33+).
- `usesCleartextTraffic="true"` в манифесте нужен только для локального WebSocket `ws://` (полезная нагрузка
  всё равно зашифрована AES-256-GCM); внешние соединения приложение не использует.

## Тестирование

- `flutter analyze` — без замечаний (72 инфо-замечания стилевого характера отключены в `analysis_options.yaml`
  или исправлены; ошибок и предупреждений нет).
- Юнит-тесты: `test/crypto_service_test.dart` (идентичность, подпись, сессионный ключ, AES-GCM, PIN и
  блокировка, Recovery Key, потоковый SHA-256) и `test/pure_logic_test.dart` (PathSanitizer, IgnoreMatcher,
  классификатор, vCard, слияние контактов, CSV).
- Примечание: в среде без установленного C-компилятора (Visual Studio Build Tools) `flutter test` не может
  собрать native-assets build hooks зависимостей (`sqlite3`, `cnativeapi`), поэтому запуск тестов и сборка
  требуют соответствующего toolchain. Установите Visual Studio 2022 Build Tools с компонентом
  «Desktop development with C++» (MSVC x64) или используйте GitHub Actions CI; нативная библиотека SQLite 3.x
  с SQLCipher поставляется пакетом `sqlite3` через hooks (`hooks.user_defines.sqlite3.source: sqlcipher`).
  Быстрая локальная проверка — `powershell -ExecutionPolicy Bypass -File tool\dev_check.ps1`.
