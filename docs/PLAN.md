# План развития LAN Sync (v3.3.x → v3.9.0 и далее)

Составлен 25.12.2026 по итогам аудита v3.3.0. Выполнен в режиме `/max`;
статусы и фактические результаты отражены в README (разделы v3.4.0, v3.4.1,
v3.5.0, v3.6.0, v3.7.0, v3.8.0, v3.9.0) и в `docs/THREAT_MODEL.md`,
`docs/E2E_CHECKLIST.md`, `docs/DEV_SETUP.md`, `docs/WINDOWS_SIGNING.md`,
`docs/BACKUP.md`.

## Доведение v8.0.0 (02.01.2027): OmniCore IPC-мост, Android-сборка lansync_native, физический E2E

- ✅ **L1–L3 (OmniCore IPC, сторона LAN Sync):** контракт v1.0 и маппинги
  (`omnicore_contract_v1.dart`), Dart IPC-клиент named pipe, Windows FFI-транспорт,
  адаптеры `CoreHost`/`VramOrchestrator`, резолвер режима (Standalone — основной),
  карточка «Интеграция с OmniCore» в «Системе», `tool/omnicore_probe.dart`,
  `docs/OMNICORE_INTEGRATION.md`, golden-фикстуры и живой тест с
  `OmniCoreHostService` (7 тестовых файлов `test/v8_omnicore_*`, 99+ тестов).
- ✅ **N1 (частично):** `lansync-native` собирается под Android ARM64/ARMv7/x86_64
  (`scripts/build_android_native.sh`, шаги в `build.yml`/`release.yml`, `.so` в
  APK — проверено на артефакте CI), загрузка по имени в `NativeDonorBridge`;
  телеметрия Windows переведена на `GetDiskFreeSpaceExW` с таймаутом на проблемных
  томах и Toolhelp-счётчик процессов (устранено зависание `sysinfo`); ⬜ расширение
  набора FFI-функций остаётся.
- ✅ **Физический E2E Android 16 (CPH2725):** установка/обновление APK поверх,
  онбординг, PIN (Argon2id), мастер настройки, дашборд, блокировка/вход, V2-хаб и
  карточка OmniCore — подробно в `docs/E2E_CHECKLIST.md`.
- ✅ **Проверки:** CI `Analyze & tests` — 1835 passed / 7 skipped / 0 failed;
  покрытие 84.6% исходный код (72732/85978) и 90.0% бизнес-логика (47676/52959);
  `cargo test --workspace` (10 крейтов), clippy/fmt; `flutter analyze` — 0 issues.
- ⬜ **Остаётся по плану ниже:** L4-сопряжение (после IPC-методов OmniCore),
  N2–N8, U1–U6, F1–F10, Q2–Q5 (покрытие к 90/95, бенчмарки, hardware-тесты),
  внешние блокеры — без изменений.

## План оставшихся работ после v7.0.0 (01.01.2027): трек LAN Sync, трек OmniCore и сопряжение

Составлен 01.01.2027 по ревизии `v7.0.0+36` (`adca60e`, зелёный CI, 8 ассетов,
1755 тестов, покрытие CI 84.7% / 90.3%) и сверке с родительским репозиторием
OmniCore. Обозначения: ✅ выполнено, ⬜ запланировано/в работе, ⛔ внешний
блокер (нужны ресурсы вне среды агента).

**Границы:** этот план — только LAN Sync. OmniCore (`D:\OmniCore`,
`github.com/thodstein/OmniCore`) — основная программа-интегратор всех проектов
экосистемы с общими дополнительными функциями (единый DEK/идентичность, служба
Session 0, VRAM-оркестратор, AI-роутер, голосовой агент, Telegram-транспорт,
общий буфер, ПРО-модули, обновления); его план ведётся в его репозитории.
**LAN Sync обязан полностью работать без OmniCore** (Standalone — основной,
полнофункциональный режим: собственные служба питания, AI-роутер, Telegram,
голосовой агент, ПРО-модули и т.д.); режим модуля (`omnicore_host`) —
опциональная надстройка, которая при наличии OmniCore подключает его общие
функции и не отнимает standalone-возможности. Живое сопряжение LAN Sync ↔
OmniCore — отдельный отложенный этап (§1.1, L4) после готовности обеих сторон.

### 1. OmniCore: проверенное состояние, граница ответственности и трек LAN Sync

#### 1.0.0 Принципы (обязательны для всех этапов)

- **Standalone-first:** каждая функция LAN Sync (питание, AI, Telegram, голос,
  ПРО, медиатека, синхронизация, чат/звонки, Vault) реализуется и тестируется
  в Standalone без OmniCore; отсутствие OmniCore не деградирует продукт и не
  является ошибкой или блокером.
- **OmniCore — интегратор:** при наличии хоста LAN Sync работает модулем
  (`omnicore_host`) и использует его общие функции (единый DEK/крипто-контекст,
  Session 0 служба питания, VRAM-оркестратор, AiRouterEngine, голосовой
  агент/экран, Telegram-транспорт, буфер обмена, ПРО-модули, центр обновлений,
  общие настройки/уведомления), но не запускает дублирующие службы и не
  захватывает эксклюзивно VRAM/микрофон/экран.
- **Один код, два режима:** переключение режима — через `OmniCoreModeResolver`
  (probe живого хоста); недоступность хоста или потеря соединения →
  автоматический возврат в полноценный Standalone без потери данных и функций.
- **Сопряжение — потом:** L1–L3 (контракт/клиент/адаптеры) готовятся на стороне
  LAN Sync без хоста; L4 (живой E2E, переключение `v2_services.dart`,
  Session 0-служба) — после готовности OmniCore-трека.

#### 1.0 Проверено 01.01.2027 (`D:\OmniCore`, `origin/main` = `c254551`, дерево чистое)

- ✅ 25 Rust-крейтов, `packages/omnicore_sdk` (Contract Freeze v1.0),
  `packages/omnicore_theme`, `apps/omnicore_hub`; `cargo test --workspace
--all-features` — 68/68 passed; Flutter-тесты 4/6/1; `cargo build -p
omnicore_host_service` собирается; `--print-contract-hashes` совпадают с
  `docs/CONTRACTS.md` (`bfa31a…`, `7b23d2…`, `c505f8…`, `cc544a…`).
- ✅ Живой IPC-прогон `OmniCoreHostService --foreground` (pipe
  `\\.\pipe\OmniCoreHost_v1`, 4-байтная **big-endian** длина + JSON-RPC 2.0,
  лимит 16 МиБ; в `CONTRACTS.md` ошибка «little-endian»):
  - доступные методы: `core.heartbeat`, `core.registerModule`,
    `core.unregisterModule`, `core.listModules`, `core.requestCryptoKey`,
    `core.events.publish`, `core.panicLock`, `core.keymap.list`,
    `core.vram.acquireLock`, `core.vram.releaseLock`, `core.vram.status`,
    `core.notify.broadcast`;
  - манифест хоста snake_case: `crypto_namespace = "omnicore-mod-lansync"`,
    `privacy_default` — скаляр (`AirgappedLocalOnly | StrictLocal |
PiiRedactedCloud | OpenCloudAllowed`), `risk_level` — `READ_ONLY…`
    (SCREAMING_SNAKE), `telegram_topics` — объекты `{topic_tag, description}`,
    обязательны `display_name`, `tools`, `hot_folders`, `voice_intents`,
    `rpa_macros`; `ModuleManifest` из `packages/omnicore_sdk` проходит только
    через маппер;
  - `core.registerModule` с маппингом → `{"registered":"lansync"}`;
    `core.requestCryptoKey` → только `key_fingerprint` (ключевой материал не
    отдаётся); VRAM: lease 256 МиБ, `available_mb` 5068, `working_limit_mb`
    5324, `reserved_dwm_mb` 820; `core.panicLock` → `master_dek_cleared:true`,
    broadcast `core.notify.broadcast {alert:"PANIC_LOCK"}`, далее heartbeat
    `unlocked:false`;
  - `omnicore_host_service` стартует с `MasterDek::generate_random()` —
    persistent unlock (BIP-39 + Argon2id) в хосте не подключён; Dart SDK
    OmniCore: `OmniCoreClient.connect()` всегда mock; `omnicore_ffi` — 6 функций.
- ✅ Вывод: блокер «нет OmniCore SDK/служб» снят; LAN Sync в `omnicore_host`
  пока не переключается — нет моста и части IPC-методов; на полноценный
  Standalone без OmniCore это не влияет.

#### 1.0.1 Граница: делает OmniCore (их трек, их репозиторий; `D:\OmniCore` не меняем)

- ⬜ Методы `OmniCoreHostService` (обратно совместимо с Contract Freeze v1.0):
  KV/секреты модуля (`core.kv.*`, `core.secret.*`), выдача ключевого материала
  или host-side AEAD API (`core.crypto.seal/open`) вместо fingerprint-only,
  `core.power.*` (capabilities/listSchedules/upsertSchedule/deleteSchedule/
  armWake/cancelWake/setExecutionState/transition/status/runSetup),
  `core.ai.*` (providers/route/stream), `core.telegram.*`
  (topics/send/edit/uploadChunk/downloadChunk/incoming), `core.voice.*`
  (PTT/transcribe/synthesize/captureScreen), `core.clipboard.*`
  (history/putText/current/clearSensitive/changes), `core.pro.*`
  (modules/setEnabled/execute), события VRAM (`core.vram.*` notify).
- ⬜ Persistent MasterDek/unlock в хосте (BIP-39 24 слова + Argon2id из
  `omnicore_crypto`) и реальный Dart IPC-клиент/FFI в их SDK.
- ⬜ Триггер сопряжения (L4): методы доступны на `\\.\pipe\OmniCoreHost_v1`; до
  этого LAN Sync их не требует и остаётся в Standalone.

#### 1.1 Трек L — мост LAN Sync к OmniCore (наш объём, делаем без хоста)

- ✅ **L1. Контрактные фикстуры и мапперы** — `packages/omnicore_sdk/lib/src/`:
  `omnicore_contract_v1.dart` (wire-формат хоста snake_case, namespace
  `omnicore-mod-lansync`, privacy 3→4: `STRICT_LOCAL→StrictLocal`
  (`AirgappedLocalOnly` — только для sensitive-категорий по согласованию),
  `SANITIZED_CLOUD→PiiRedactedCloud`, `FULL_CLOUD→OpenCloudAllowed`,
  `risk_level`, topics-объекты, tools/hot_folders/voice_intents/rpa_macros/
  keymap/ai_slot_request `{P2Background, 512, 30}`); мапперы
  `HostEvent↔OmniEvent`, VRAM lease/status; golden-фикстуры реальных ответов
  хоста в `test/fixtures/omnicore_host_v1/`. DoD: unit-тесты round-trip и
  негативов (namespace, enum, дубликаты, лимит 16 МиБ), манифест LAN Sync
  проходит валидацию OmniCore `ModuleManifest::validate` (эталон — JSON из
  `listModules`).
- ✅ **L2. Dart IPC-клиент named pipe** — `lib/v2/omnicore/omnicore_ipc_client.dart`:
  Windows `\\.\pipe\OmniCoreHost_v1`, big-endian 4-байтная длина, ≤16 МиБ,
  JSON-RPC 2.0 (id-корреляция, поток notifications, типизированные ошибки
  `-32xxx`), таймауты, heartbeat, реконнект с backoff, секреты не логируются,
  инъекция транспорта. DoD: тесты фрейминга (частичные чтения, len=0, >16 МиБ,
  невалидный JSON), корреляция при интерливинге broadcast-уведомлений, ошибки,
  реконнект/таймаут.
- ✅ **L3. IPC-адаптеры хостов LAN Sync SDK** — `lib/v2/omnicore/ipc_hosts.dart`:
  `CoreHost` (register/heartbeat/panicLock/events; `readValue/writeValue/
readSecret/writeSecret/deriveNamespaceKey` — честная ошибка
  `HostMethodUnavailable` до появления методов хоста), `VramOrchestrator`
  (requestLease/releaseLease/availableMb; events), `OmniCoreModeResolver`
  (probe pipe → `omnicore_host` только если доступны все 8 хостов, иначе
  полноценный `standalone` + диагностика в разделе «Система»; ни одна функция
  LAN Sync не остаётся доступной только в режиме хоста). DoD: тесты с in-memory
  fake-транспортом; никакой имитации успеха для отсутствующих методов;
  standalone-поведение не меняется.
- ✅ **Статус L1–L3 на 02.01.2027:** реализовано и покрыто тестами
  (`test/v8_omnicore_contract_test.dart`, `v8_omnicore_ipc_client_test.dart`,
  `v8_omnicore_ipc_hosts_test.dart`, `v8_omnicore_live_host_test.dart`,
  фикстуры `test/fixtures/omnicore_host_v1/`): контракт v1.0 и мапперы,
  Dart IPC-клиент с переподключением/уведомлениями, Windows FFI-транспорт
  named pipe, адаптеры `CoreHost`/`VramOrchestrator`, резолвер режима,
  карточка «Интеграция с OmniCore» в разделе «Система», документация
  `docs/OMNICORE_INTEGRATION.md`. Живой интеграционный тест с
  `OmniCoreHostService` запускается при наличии бинаря хоста.
- ⬜ **L4. Сопряжение (отложено — «потом»)** — после готовности OmniCore-трека:
  E2E с реальным `OmniCoreHostService --foreground` (Windows CI job), установка
  Session 0-службы (admin), переключение `lib/v2/v2_services.dart`
  (`mode: ModuleHostMode.standalone` → resolver), проверка инвариантов
  `OmniCoreModuleAdapter.verifyHostInvariants()`, `docs/OMNICORE_INTEGRATION.md`,
  E2E-чек-лист.

### 2. Трек N — нативные слои и доноры (Rust/FFI/Android, standalone-путь)

- ⬜ **N1. Rust ↔ Flutter:** сборка `lansync_native` под Android ARM64
  (NDK/cargo-ndk, jniLibs, упаковка в APK) + CI job; расширение FFI
  (BLAKE3/FastCDC/zstd потоково, int8-поиск, Privacy Gate PII,
  Telegram-конверты, power-решения, Screen Recall/OCR, Self-Updater-план);
  `flutter_rust_bridge` v2/cargokit для всех крейтов либо расширение текущего
  C ABI; тесты загрузки библиотек Windows и Android.
- ⬜ **Статус N1 на 02.01.2027:** ✅ `lansync-native` собирается под Android
  ARM64/ARMv7/x86_64 (`scripts/build_android_native.sh`, шаги в
  `build.yml`/`release.yml`, `.so` в `android/app/src/main/jniLibs/<abi>/`,
  загрузка по имени `liblansync_native.so` в `NativeDonorBridge`);
  `arboard`/`self-replace` ограничены десктопом (cfg в Cargo.toml, на Android —
  платформенные каналы), `sysinfo`/`notify` собираются для Android; на Windows
  телеметрия не зависит от блокирующих `sysinfo::Disks`/`refresh_processes`:
  диски — `GetDiskFreeSpaceExW` с таймаутом 200 мс на том и запоминанием
  зависших корней, процессы — Toolhelp-снимок; ⬜ расширение набора
  FFI-функций (BLAKE3/FastCDC/zstd/int8/PII/Telegram/power/OCR/updater)
  остаётся.
- ⬜ **N2. Telegram MTProto:** реальный клиент на `grammers` + `rustls`
  (пользовательский аккаунт, чанки 2–4 ГБ, `FLOOD_WAIT`/ретраи, 5 топиков,
  сессия только в SecretStore, ротация/восстановление) в `lansync_tg` +
  `lansync_native` + Dart; интеграция `#inbox_media`, `#index_sync`,
  `#on_demand`, `#control`, `#ai_chat`. ⛔ нужны API ID/hash и аккаунт.
- ⬜ **N3. Сетевой транспорт:** Rust-сервер по требованию (0% CPU/RAM,
  подъём <100 мс, IPC с Session 0), HTTP/3 QUIC (`axum`+`quinn`), HTTP/2
  TLS 1.3 + pinning, mDNS `_lansync._tcp.local` (`mdns-sd`), P2P `iroh`;
  интеграция с Android-клиентом и центром передач; soak 10 ГБ LAN с BLAKE3.
- ⬜ **N4. Локальный CV/AI:** `ort` DirectML/CUDA/CPU (FP16/INT8, rayon
  fallback), модели SigLIP/SCRFD 640/NMS 0.4/ArcFace 512/DBSCAN 0.62;
  `sqlite-vec` как реальная таблица `vec0`; FFmpeg-превью/4-с клипы
  (NVDEC/DXVA2), AVIF/libvips; менеджер моделей (URL/лицензии/размеры/VRAM/
  RAM/NVMe, докачка, OOM/CPU-fallback); бенчмарки ≤35 мс и <50 мс на 30k.
- ⬜ **N5. Голосовой/экранный агент:** `xcap` DXGI (<15 мс, мультимониторы),
  `uiautomation-rs`, Set-of-Mark, VLM (Gemini Computer Use/OpenRouter/
  UI-TARS-1.5-7B/Qwen2.5-VL-7B), `enigo`, `openWakeWord`, Silero VAD,
  `whisper-rs`/`sherpa-rs`, Piper/WinRT TTS; Kill-Switch, подтверждения,
  Privacy Gate экрана, удалённое управление Android (iroh/`#control`) — E2E.
- ⬜ **N6. Питание Windows Session 0:** Rust-служба `LanSyncPowerService`
  (`windows-service`, LocalSystem, Session 0, <10 МБ ОЗУ), `OneClickPowerSetup`
  (установка/запуск, `PowrProf.dll` RTCWAKE, `powercfg /hibernate on`,
  `ITaskService WakeToRun`, диагностика `PowerPlatformRole`/ACPI S0/S4/WoWLAN),
  триггеры Cron/Calendar/interval/one-time/WoL, лимит 5 мин–16 ч, политики
  `SMART_SYNC_WITH_CAP`/`FIXED_WINDOW`/`STAY_AWAKE`, S4/S0/S3/S5, тихий wake,
  `UserActivityGuard`, `BatteryGuard` <20%, журнал без секретов.
- ⬜ **N7. Экосистема ПРО — реальные адаптеры:** Screen Recall (xcap/OCR/
  Tantivy/`sqlite-vec`, кольцо 7–14 дней, blacklist, Panic Lock); Meeting
  Scribe (WASAPI Loopback/cpal 2 канала + STT, протокол, DocRadar-экспорт);
  Zero-Lag KVM (NVENC/Media Foundation → iroh QUIC → Android MediaCodec,
  <150 мс, Privacy Curtain, ввод enigo); Continuity Clipboard (Win32
  `AddClipboardFormatListener`/arboard + Android ClipboardManager, E2EE,
  фильтр секретов/30 с, история 200); Visual RPA (`rdev` + UIA запись,
  `enigo` воспроизведение, JSON v1, ≤2 с/шаг, 0 токенов LLM); Trip Guard/
  hot folders (`sysinfo`/`notify` уже в `lansync_native` — довести тревоги
  `#control`/Panic Lock); Self-Updater (`self-replace` + Ed25519, журнал,
  откат, Android APK install).
- ⬜ **N8. Android:** MediaStore-фон до конца (реальная фоновая обработка
  WorkManager/JobScheduler + извещение Dart), Keystore, MediaCodec,
  ClipboardManager, `READ_MEDIA_VISUAL_USER_SELECTED`, launcher-иконка/OEM-фон/
  FGS звонка на устройстве, instrumented-тесты, in-app APK-обновления,
  OEM-подсказки автозапуска/battery exemption.

### 3. Трек U — редизайн остальных экранов и доступность

Редизайн ядра (тема/токены/AppShell/дашборд/V2-хаб) выполнен в v6.0.0;
распространить на остальные экраны:

- ⬜ **U1. Чат и звонки:** `lib/ui/chat/chat_screen.dart`,
  `call_screen.dart`, `video_call_screen.dart`, `chat_threads_dialog.dart` —
  единые карточки/бабблы/панели/анимации/тёмная тема.
- ⬜ **U2. Vault:** вкладки паролей/TOTP/контактов/заметок/passkeys, редакторы,
  генераторы, импорт/экспорт, диалоги подтверждения.
- ⬜ **U3. Настройки:** `devices_security_screen.dart` и секции,
  `automation_rules_section.dart` (конструктор правил), `categories_screen.dart`,
  `backup_*`, `update_section.dart`, `trash_dialog.dart`,
  `battery_diagnostics_dialog.dart`.
- ⬜ **U4. Устройства/дашборд:** `remote_browser_dialog.dart`,
  `transfer_center_dialog.dart`, `quick_share_dialog.dart`,
  `share_links_dialog.dart`, `cloud_mode_dialog.dart`, раздел «Система».
- ⬜ **U5. Медиа/поиск/логи/онбординг:** `media_gallery_dialog.dart`,
  `command_palette.dart`, `logs_screen.dart`, онбординг, экран блокировки.
- ⬜ **U6. Доступность/локализация/визуальный QA:** состояния
  loading/empty/error/skeleton, `Semantics`, контраст AA, 320dp–4K,
  textScale 2.0, reduce motion, иконки/плотность, скриншоты, `l10n_scan`=0
  (ru/en/de/es).

### 4. Трек F — функциональные фичи сверх ТЗ

- ⬜ **F1. Медиатека:** пользовательские и совместные альбомы, карта
  геолокаций, HEIC/RAW/live, редактирование/поворот/обрезка, шаринг альбомов,
  «воспоминания», дедупликация с выбором лучшего кадра.
- ⬜ **F2. Syncthing-style:** health/статус устройств, pause/resume по
  устройству, версии файлов, конфликт-центр, granular folder sync, метрики
  скорости/очереди.
- ⬜ **F3. LocalSend-style:** Nearby-приём без сопряжения (PIN/QR), быстрая
  отправка на несколько устройств, прогресс/отмена, clipboard-каналы.
- ⬜ **F4. KDE Connect-style:** уведомления с ответами, медиа-контроль, поиск
  устройства, презентационный пульт, общий буфер/файлы.
- ⬜ **F5. Vault/Bitwarden/KeePassXC-style:** создание/управление passkeys,
  папки/иконки TOTP, экспорт KDBX/1PUX, аудит слабых/повторных/утечек,
  emergency access/recovery, автозаполнение карт/адресов/identities.
- ⬜ **F6. AI-центр/Open WebUI/LibreChat/Jan-style:** мультимодальный чат с
  вложениями/историей/папками/шаблонами, сравнение моделей, токены/стоимость,
  локальный менеджер моделей (скачивание/удаление/квантование/VRAM), RAG по
  галерее/документам, агентные сценарии, экспорт чатов.
- ⬜ **F7. Telegram-мост:** 5 топиков, очередь/метрики, статус/ошибки
  `FLOOD_WAIT`, ротация ключей, восстановление, AI-бот в `#ai_chat`
  (после N2 и реальных ключей).
- ⬜ **F8. Питание/Session 0:** `OneClickPowerSetup`, расписания/профили,
  журнал, диагностика ACPI/WoWLAN, отмена/продление сна, battery guard.
- ⬜ **F9. Агент/ПРО:** голосовые сценарии, запись/воспроизведение RPA,
  Screen Recall с поиском/OCR, Scribe с протоколом/экспортом, KVM/Privacy
  Curtain, Trip Guard/тревоги, hot folders, Self-Updater.
- ⬜ **F10. Android/Windows-интеграции:** share target, App Shortcuts/плитки/
  виджеты, контекстное меню Проводника, deep links, tray/autostart, in-app
  обновления, биометрия/PIN, OEM-подсказки.

### 5. Трек Q — качество, тесты, покрытие, CI и бенчмарки

- ⬜ **Q1. Покрытие:** держать гейт ≥80% исходного кода / ≥90% бизнес-логики
  (факт CI v7: 84.7% / 90.3%) и поднять до **90% / 95%**; добить
  `voice_screen_agent.dart`, `ai_router_engine.dart`,
  `telegram_bridge_service.dart`, `trip_guard_service.dart`,
  `self_updater_service.dart`, `visual_rpa_service.dart`,
  `meeting_scribe_service.dart`, `continuity_clipboard_service.dart`,
  `kvm_service.dart`, `screen_recall_service.dart`; глубокие ветки
  `sync_engine.dart` (`_runSync`, worker-пути, конфликты, pull-control,
  watchdog), `app_database.dart` (`open/openWithEncryption` с SQLCipher),
  `sftp_target.dart`; UI: `chat_screen`, `vault_passwords_tab`,
  `vault_totp_tab`, `automation_rules_section`, `devices_security_screen`,
  `app_shell`, `call_screen`, `remote_browser_dialog`, `media_gallery_dialog`,
  V2-секции.
- ⬜ **Q2. Rust:** property/fuzz для BLAKE3/FastCDC/zstd, crypto-векторы
  HKDF/ChaCha20-Poly1305/BIP-39, SQLCipher+`sqlite-vec` (без ключа — ошибка),
  anti-replay/rate-limit, миграции, FFI-тесты Windows/Android.
- ⬜ **Q3. Платформы:** Android instrumented-тесты (permissions/FGS/notification/
  autostart/MediaStore/Keystore), Windows smoke на чистом профиле,
  nightly/hardware-тесты (GPU/Session 0/камеры/устройства) с фиксацией в
  `docs/E2E_CHECKLIST.md`; JS-тесты расширения в CI уже есть — держать.
- ⬜ **Q4. Бенчмарки/soak:** 30k таймлайн/поиск, 10 ГБ LAN, 2 ГБ Telegram,
  OCR/лица/видео, VRAM/RAM/питание.
- ⬜ **Q5. CI/релиз:** Android NDK-сборка `lansync_native`, проверка подписи
  DLL, подпись EXE+DLL+установщик+MSIX при наличии сертификата, `verify_release`,
  авто-релиз после зелёного CI.

### 6. Трек D — документация и релизы

- ⬜ Обновлять по мере закрытия этапов: `README.md`, `docs/PLAN.md`,
  `docs/THREAT_MODEL.md` (новые активы/угрозы: нативные доноры, медиатека, AI,
  Telegram, агент, ПРО, OmniCore-мост), `docs/E2E_CHECKLIST.md`,
  `docs/DEV_SETUP.md`, `docs/ADR-002-lansync-v2-native-core.md`,
  `docs/DONORS.md`, `docs/DONOR_INTEGRATION.md`, `docs/DESIGN_SYSTEM.md`,
  `docs/RELAY.md`, `docs/BACKUP.md`, `docs/UPDATES.md`, `docs/PRIVACY_CLOUD.md`,
  `docs/OMNICORE_INTEGRATION.md` (при L4).
- ⬜ Релиз `v8.0.0` после закрытия этапов: версия в `pubspec.yaml`,
  `AppVersion` (`update_service.dart`), `installer/lan_sync.iss`, README;
  коммиты/теги в `origin/main`, `git status` чистый, 8 ассетов, зелёный CI.

### 7. Внешние блокеры (честно; не закрываются кодом в текущей среде)

- ⛔ Windows Authenticode/MSIX-сертификат (`WINDOWS_CERT_PFX_BASE64`,
  `WINDOWS_CERT_PASSWORD`, Publisher для MSIX) — подпись EXE/DLL/установщика/
  MSIX, SmartScreen.
- ⛔ Физический E2E: 3+ устройства, Android 14–16, камеры/микрофоны, OEM
  Xiaomi/Huawei/Samsung, реальный NAS, in-app обновления, заполнение
  `docs/E2E_CHECKLIST.md`.
- ⛔ Production TURN/relay (домен/TLS/деплой, NAT/CGNAT, Wi-Fi↔LTE) и
  публикация браузерного расширения в Chrome Web Store/Edge Add-ons.
- ⛔ Telegram API ID/hash и пользовательский аккаунт (ToS, `FLOOD_WAIT`,
  передача 2 ГБ).
- ⛔ Реальные AI-ключи и целевое железо 6 ГБ VRAM/32 ГБ RAM/NVMe (Qwen2.5-VL-7B
  Q4_K_M без OOM, ≤35 мс инференс, <50 мс поиск 30k).
- ⛔ Windows Session 0 admin-сессия (установка/запуск `LanSyncPowerService`,
  S4 → RTC wake → синхронизация → Hibernate).
- ⛔ MSVC Build Tools локально (локальный `flutter test` с SQLCipher-hooks).
- ⛔ Нативные донорские Tensor/ONNX/FFmpeg-бинари и Android NDK требуют целевой
  сборки/загрузки; без внешних ключей часть сценариев проверяется только
  контрактными/фикстурными тестами.
- ⬜ OmniCore-сторона — не блокер LAN Sync: отдельный трек в `thodstein/OmniCore`
  (§1.0.1), сопряжение (L4) — после готовности их IPC-методов. LAN Sync
  полностью работает без OmniCore (Standalone), OmniCore — основная
  программа-интегратор экосистемы с общими функциями.

### 8. Приоритетный порядок выполнения

1. **P0-код без внешних зависимостей (сейчас):** L1–L3 (фикстуры/мапперы,
   IPC-клиент, адаптеры на нашей стороне), N1 (Android NDK-сборка
   `lansync_native` + FFI), Q1 (рост покрытия к 90/95), U1–U6 (редизайн
   остальных экранов), документация/CI — всё это не требует OmniCore и железа.
2. **P1-нативные слои (standalone):** N3 (Rust-сервер/QUIC/iroh/mDNS), N4
   (ort/FFmpeg/AVIF/sqlite-vec), N6 (служба Session 0), N2 (каркас grammers +
   тесты без аккаунта), N5/N7 (реальные адаптеры агента и ПРО), N8 (Android
   фон/Keystore/обновления), Q2–Q4.
3. **P2-фичи сверх ТЗ:** F1–F10 после соответствующих нативных слоёв.
4. **P0-внешние (по мере появления ресурсов):** сертификат, relay/TURN,
   Telegram API ID/аккаунт, AI-ключи/GPU, Session 0 admin, устройства,
   MSVC, публикация расширения.
5. **Сопряжение с OmniCore (L4, опция):** после готовности обоих треков —
   живой E2E, Session 0-служба, переключение `v2_services.dart` на resolver;
   Standalone остаётся полноценным основным режимом без OmniCore.
6. **Релиз v8.0.0:** версии, документация, зелёный CI, 8 ассетов, чистый git.

## Доведение v7.0.0 (01.01.2027): нативные донорские Rust-крейты и FFI

- ✅ **R1/R2 (реальные доноры):** `rust/crates/lansync_native` (cdylib) —
  скомпилированы исходники донорских крейтов `arboard 3.7.0`,
  `sysinfo 0.30.13`, `notify 6.1.1`, `self-replace 1.5.1` (Cargo.lock
  зафиксирован; лицензии/источники в `docs/DONORS.md` §6.1 и
  `docs/DONOR_INTEGRATION.md` §1.1): буфер обмена, телеметрия, горячие папки,
  атомарная замена бинарника. `lib/v2/native/native_donor_bridge.dart`
  (`dart:ffi`, `ffi ^2.1.0`) + интеграция в `DonorFeatureService`/`V2Services`.
- ✅ **R4:** `cargo test -p lansync-native` — 7 тестов (реальные
  `notify`-события, `sysinfo`-метрики, FFI-контракт); `test/v7_native_donor_bridge_test.dart`
  — реальная загрузка DLL; `flutter analyze` — 0; полный CI/покрытие — в
  отчёте/README.
- ✅ **R7:** CI собирает `lansync-native` перед тестами и упаковывает DLL в
  Windows ZIP/установщик/MSIX (`build.yml`/`release.yml`); версия `7.0.0+36`.
- ⛔ **Остальные внешние слои** (grammers, ort, iroh/quinn, WASAPI/NVENC,
  whisper/Piper, Windows Session 0, Android NDK-сборка native-крейта,
  физическая приёмка) остаются честными блокерами/адаптерами.

## Доведение v6.0.0 (31.12.2026): редизайн, доноры, нативные MediaStore-мосты и покрытие 80/90

- ✅ **Редизайн (R3):** `LanSyncThemeTokens`/`LanSyncSpacing`/`LanSyncElevation`/
  `LanSyncMotion`/`LanSyncTypography`, компонентные темы Material 3, новый
  адаптивный `AppShell` (sidebar 88/264 dp, pill-индикатор, поиск, мобильный
  AppBar/NavigationBar), обновлённые бренд/`QuickActionTile`/`ExpressiveSurface`/
  `SyncGauge`/скелетоны, hero-дашборд, редизайн V2-хаба; `docs/DESIGN_SYSTEM.md`.
- ✅ **Доноры (R2):** `DonorFeatureService` (умные альбомы Immich-style,
  инсайты/health медиатеки, здоровье устройств, шаблоны промптов, Nearby/
  быстрые действия, матрица доноров), раздел «Доноры» в V2-хабе, поиск/альбомы
  в Offline-галерее, чипы промптов в AI-помощнике, карточки метрик Telegram/
  бейджи ПРО; `docs/DONOR_INTEGRATION.md` + `docs/DONORS.md`.
- ✅ **Остатки (R1):** раздел «Система» (launcher-иконка classic/teal/dark,
  OEM-фон 15–1440 мин/charging/unmetered/подсказки/настройки, статус FGS
  звонка); загрузка локальных моделей по URL через `HttpModelDownloader`
  (валидация/прогресс/отмена), проверка Ollama/LM Studio; нативный Android
  `MediaV2Bridge.kt` + `MediaV2JobService.kt` (permissions/partial access,
  MediaStore-запрос/чтение/ContentObserver/JobScheduler) в `MainActivity`/
  манифесте.
- ✅ **Покрытие/тесты (R4):** новые `test/v6_*` (редизайн, доноры, V2-UI,
  core/sync/backup, v2 AI/agent/pro, UI vault/chat/devices/настроек/правил) —
  покрытие в CI **84.7%** исходного кода без `*.g.dart` (72228/85248),
  **90.3%** бизнес-логики (47220/52285); CI-гейт
  `--min 90 --min-overall 80`; полный прогон **1755 passed, 4 skipped,
  0 failed**; `flutter analyze --no-pub` — 0 issues; `l10n_scan`/`secret_scan`
  — 0; `dependency_audit`/`osv_audit` — OK; Rust — 283 теста, clippy/fmt.
- ✅ **Guardrails (R5):** без Python/Node/Electron/Docker/WSL2 в продукте;
  E2EE/PathSanitizer/SHA-256/BLAKE3/SecretStore/AES-256-GCM/AAD/Ed25519 не
  ослаблены; секреты не логируются.
- ✅ **Документация (R6):** README, PLAN, THREAT_MODEL, E2E_CHECKLIST,
  DEV_SETUP, DONORS, DONOR_INTEGRATION, DESIGN_SYSTEM, профильные docs.
- ⏳ **Релиз/CI (R7):** версия `6.0.0+35`, коммит/push, зелёный CI, тег
  `v6.0.0`, 8 ассетов — контроль в процессе выполнения.

## Доведение v3.10.0 → v3.11.0 → v4.0.0 (29.12.2026): полный остаток плана

- [x] **v3.10.0 · Потоковый SFTP (п. 1.5)**: `BackupTargetAdapterStreaming` и
      `SftpSessionStreaming` (extension с fallback для старых fake-адаптеров),
      чанки ≤256 КиБ, стабильный `.<имя>.part`, докачка с offset, потоковый
      SHA-256 локально и на сервере до `rename`, потоковое скачивание в
      локальный `.part` с лимитом `maxDownloadBytes` и запретом symlink/папок;
      тесты `test/v310_backup_streaming_test.dart` (8 МиБ, resume, SHA-mismatch,
      лимиты, fallback, делегирование).
- [x] **v3.10.0 · Инкрементальные бэкапы (п. 2.2)**: `IncrementalBackupService`
      — цепочка полный `.lsyncfull` + инкременты `.lsyncinc` (upsert/delete по
      PK, tombstones), манифест `lan-sync-backup-chain.json`, AES-256-GCM ключом
      эпохи с AAD, обёртка ключа PBKDF2-HMAC-SHA256 ≥100 000 + AES-GCM, SHA-256
      конверта/файла, восстановление на любую точку с предварительной проверкой
      всей цепочки, `verifyChain`, ретенция без разрыва цепочки, ротация
      ключа/смена фразы, `cleanupTempFiles`, совместимость со старыми
      `.lsyncbackup`; экспорт/импорт настроек внешних целей без секретов;
      UI `BackupChainDialog`; тесты `v310_incremental_backup_test.dart`,
      `v310_backup_config_export_test.dart`.
- [x] **v3.10.0 · Мультиустройство 3+ (п. 3.1.1)**: Drift schema v11
      (`PairedDevices`: x25519_public_key, role, group_label, key_id,
      network_policy, revoked_at, last_seen_at, last_route; X25519-ключ
      пишется при сопряжении; миграция с любой старой версии идемпотентна);
      `DeviceRegistryService` (роли owner/trusted/guest, метки, политики сети,
      отзыв/восстановление, присутствие, события, исключение отозванных);
      `TransferRouterService` (получатели, типы payload, матрица сетей,
      fallback LAN→облако, офлайн-очередь в KV без секретов, независимые
      очереди/лимиты/повторы, пауза/отмена/повтор, фактический маршрут и
      причина); UI `SendToDeviceDialog`; loopback 3+ узлов и матрица в
      `test/v310_multidevice_router_test.dart`.
- [x] **v3.10.0 · Облако в одно нажатие (п. 3.1.2)**: `CloudModeService`
      (тумблер, явное согласие на облако/мобильные данные, Wi-Fi only,
      роуминг, экономия заряда, месячный лимит, квитанции, kill switch,
      авто-подключение через relay, LAN↔облако, keepalive/переподключение,
      журнал без токенов); `CloudAccessToken` (Ed25519, TTL 5 мин, привязка
      room/self/peer, отзыв); relay-сервер `--auth-public-key`/
      `LAN_SYNC_RELAY_AUTH_PUBLIC_KEY` (401/403, метрики, обратная
      совместимость без ключа); негативные тесты недешифруемости relay;
      UI `CloudModeDialog` и тумблер на дашборде; `docs/PRIVACY_CLOUD.md`,
      `docs/RELAY.md`; тесты `v310_cloud_mode_test.dart`,
      `v310_cloud_token_test.dart`.
- [x] **v3.10.0 · Медиа-галерея (п. 3)**: `MediaGalleryService` (фото/видео/
      голосовые из индекса и чата, фильтры/поиск/пагинация, проверка
      путей/лимитов/отсутствующих файлов), `MediaPreviewCache` (LRU 128 МиБ),
      `ExifSanitizer` (JPEG/PNG/WebP без EXIF/XMP/GPS, потоковый `sanitizeFile`),
      `MediaGalleryDialog` (изображения/видео/аудио, безопасное сохранение);
      тесты `v310_media_gallery_test.dart`.
- [x] **v3.10.0 · Автозаполнитель Vault 2.0 (п. 3)**: мост API v2
      (`/api/ping`, `/api/entries`, `/api/password`, `/api/totp`, `/api/card`,
      `/api/address`, `/api/passkeys`, `POST /api/passkey/assertion` ES256),
      строгий origin/rpId binding, маскирование, CVV только по явному запросу,
      rate-limit, security-заголовки/CSP; расширение `browser_extension 2.0.0`
      (логины/TOTP/карты/адреса/passkey assertion, MAIN-world hook, онбординг,
      CSP, без eval/innerHTML/внешних скриптов, JS-тесты); тесты
      `v310_vault_autofill_test.dart`, `browser_extension/test`.
- [x] **v3.10.0 · Rules Engine 4.0 (п. 2.4/3)**: триггеры charging, geofence
      (без координат, только zoneId/метка + провайдер), timeReached,
      NetworkState; конструктор условий `RuleCondition` (AND/OR, ограничения
      глубины/узлов/длины значений, операторы), dry-run всех 11 действий с
      трассировкой без побочных эффектов, лимиты правил/полей/cron/частоты
      webhook, подписанные Ed25519 ревизии правил (`RuleRevisionStore`) с
      проверкой/откатом; UI-конструктор и история версий; тесты
      `v310_rules4_test.dart` + регрессии `rules_v3`/`rules_dry_run`/
      `rule_webhook`.
- [x] **v3.10.0 · Надёжность фона, OEM-батарея, диагностика (п. 1.7/3)**:
      Android MethodChannel `getBackgroundRestrictions` и
      `getNetworkTransport`; `BatteryDiagnosticsService` + диалог «Фон и
      батарея» (OEM-бренды, оптимизация батареи, экономия, фон, лимит
      dataSync Android 15); `BackgroundResumeService` (возобновление
      прерванных передач с cooldown); `LogExportService` (редакция паролей/
      токенов/JWT/Bearer/PEM/seed, каталог кодов ошибок и рекомендаций);
      `tool/secret_scan.dart` в CI; тесты `v310_background_services_test.dart`.
- [x] **v3.11.0 · Видеозвонок 1:1 (п. 3.1.3)**: `WebRtcGateway`/
      `DeviceWebRtcGateway` на `flutter_webrtc 1.8.0` (Android/Windows),
      `VideoCallService` — signaling `video_call_invite/accept/reject/ice/end`
      поверх E2EE `SecureConnection`, ICE host/STUN/TURN, LAN/облако,
      входящий/исходящий вызов, mute/камера/переключение камеры/динамик/PiP/
      таймер/история, разрешения и уведомления, ICE restart при смене сети,
      очистка треков/peer connection; UI `VideoCallOverlay`/
      `VideoCallHistoryDialog`; loopback/fake-медиа тесты
      `v311_video_call_test.dart`, `v311_webrtc_gateway_test.dart`.
- [x] **v3.11.0 · Chat 3.0 и групповые ключи (п. 3)**: schema v11
      (`thread_root_id`, мягкое удаление, `waveform_json`, `media_mime`,
      `ChatMessageHistories`, `ChatGroupKeyEnvelopes`), ветки/ответы,
      редактирование с историей/откатом, мягкое удаление с заглушкой,
      голосовые с волной, видеосообщения, поиск вложений, RPC
      `chat_history_request`/`chat_group_key_envelope`; `GroupKeyService`
      (AES-256 ключ эпохи, X25519+HKDF+AES-GCM обёртки на участника,
      Ed25519-подпись, ротация/исключение, шифрованные групповые сообщения,
      отсутствие открытого ключа в БД); UI-диалоги ветки/истории/ключей;
      тесты `v311_chat3_test.dart`, `v311_group_keys_test.dart`.
- [x] **v4.0.0 · Онбординг 2.0, поиск/палитра, темы, доступность (п. 3)**:
      пятишаговый мастер онбординга с сохранением языка/темы/профиля/папок/
      бэкапов; `FuzzyMatcher`, расширенный `GlobalSearchService` (правила,
      настройки, вложения, 10k записей), палитра с фильтрами/подсветкой/
      клавиатурой/недавними запросами/действиями; `ThemeStudioDialog` (тема/
      акценты/стиль значков/анимации/reduce motion), исправленный контраст AA,
      Semantics/фокус/адаптив 320dp–4K; тесты `v40_search_test.dart`,
      `v40_ux_test.dart`, `v40_a11y_test.dart`.
- [x] **v4.0.0 · Качество, тесты, производительность, документация**:
      fuzz/property-тесты и бенчмарки, покрытие **76.8%** исходного кода без
      `*.g.dart` (45030/58669) и **87.0%** бизнес-логики (29464/33860) при
      порогах ≥75%/≥85% (гейт `--min 85 --min-overall 75`), `secret_scan` в CI,
      SBOM/OSV/dependency_audit, ADR и обновлённые
      README/PLAN/THREAT_MODEL/BACKUP/DEV_SETUP/E2E_CHECKLIST/UPDATES/
      WINDOWS_SIGNING/RELAY/PRIVACY_CLOUD.
- **Честные ограничения v3.10.0–v4.0.0**: Windows Authenticode-подписи
  EXE/установщика/MSIX требуют `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD`
  (в CI dry-run); физический E2E Windows↔Android (3+ устройства, Wi-Fi↔LTE,
  реальные камеры/микрофоны, TURN-хостинг, OEM-прошивки) недоступен в среде —
  автоматизирован loopback/эмулятором/тестами и зафиксирован в
  `docs/E2E_CHECKLIST.md`; production-провайдер геозон требует платформенного
  `GeofenceProvider` (координаты не хранятся в правилах/истории); на Android
  foreground-типы `camera|microphone` разрешены в манифесте, но запуск
  отдельной FGS для звонка требует ручной проверки на устройстве; создание
  passkey в браузерном расширении не выполняется (только assertion; создание —
  в Vault приложения); Expo/лаунчер-иконка Android не меняется динамически
  (меняется внутриприложенческий стиль значков); CVV не автозаполняется
  расширением.

## LAN Sync v2.0: личное облако («мини-Immich»), автономное питание ПК, Offline-First кэш, E2EE Telegram-мост и гибридный AI (ТЗ от 29.12.2026)

Статус: **✅ выполнено в достижимом объёме (30.12.2026)**, внешние блокеры и
неподключённые нативные адаптеры честно перечислены в сводке ниже. Пункты со
значком ⬜ ниже сохранены как исходный текст плана; фактические статусы — в
сводке. Базовая точка — `v4.0.0+33` (релизы v3.10.0–v4.0.0 и покрытие
76.8%/87.0% уже выполнены и опубликованы).
Целевые платформы v2.0: Windows 10/11 x64 (GPU 6 ГБ VRAM, 32 ГБ RAM, NVMe SSD) +
Android ARM64 API 28–35. Стек: Flutter/Dart 3.x + Rust 2021
(`flutter_rust_bridge` v2 + cargokit), SQLite/SQLCipher + `sqlite-vec`,
Win32 API / Kotlin (Android NDK).

Обозначения: ✅ выполнено, ⬜ запланировано, ⛔ внешний блокер/нужна физическая
приёмка. Пункты v2.0 добавляются в план без изменения старых выполненных
разделов и без дублирования уже существующих сервисов LAN Sync.

### Сводка выполнения v2.0 и остатков v4.0.0 (30.12.2026)

- ✅ **Этап 0:** Rust 2021 workspace `rust/` из 9 крейтов (`lansync_core`,
  `lansync_storage`, `lansync_net`, `lansync_power`, `lansync_tg`,
  `lansync_vision`, `lansync_ai`, `lansync_agent`, `lansync_pro`) —
  BLAKE3/FastCDC/zstd, int8/Packed2, `.sync-tmp`/`.conflict-copy`/resume,
  питание/guard'ы, BIP-39/HKDF/ChaCha20-Poly1305/anti-replay/очередь, CV/DBSCAN/
  NMS, Privacy Gate/AI-router/SSE, агент и 7 модулей ПРО; **283 Rust-теста**,
  `cargo clippy --workspace --all-targets -- -D warnings`, `cargo fmt --check`;
  `packages/omnicore_sdk` (`ModuleManifest module_id=lansync`,
  `crypto_namespace=lansync`, 5 topics, privacy defaults, `ai_slot_request
P2_BACKGROUND`, host-адаптер + standalone), `docs/ADR-002-lansync-v2-native-core.md`,
  `docs/DONORS.md`. Drift schema **v12** (11 новых таблиц, миграция v11→v12,
  каскады/индексы, portable KV без секретов, `app_database.g.dart`).
  ⛔ `flutter_rust_bridge` v2/cargokit и тяжёлые адаптеры (grammers/rustls,
  axum/quinn/iroh/mdns-sd, ort DirectML/CUDA, xcap/UIA/enigo, WASAPI/whisper/
  Piper/openWakeWord, NVENC/MF, notify/sysinfo/self_replace, Windows Session 0
  service) не подключены — реализованы чистые крейты, Dart-сервисы и
  платформенные контракты; требуют целевого оборудования/следующего слоя.
- ✅ **Этап 1:** `OfflineMediaRepository` (timeline keyset, поиск, counts,
  soft-delete, 30k-оценка), `VectorIndexService`/`Int8VectorCodec` (512/768 dim
  int8 = 512/768 байт; 128/192 байта — Packed2 в Rust), `SqliteVecSupport`
  (детект `vec_version()`, `vec_clip_index`) с честным точным int8-fallback,
  `FaceClusteringService` (DBSCAN cosine 0.62, NMS IoU 0.4), `TieredStorageManager`
  (pinned/hot/cold, квоты 2/5/10/20 ГБ, порог 90%, вытеснение только
  `synced_verified=1`, ~660 МБ на 30k), `MediaDerivativesService` (WebP 360px
  q75/q60, quality/hash/dedup; AVIF-энкодера в `image` нет — AVIF идёт через
  нативный канал ПРО с fallback на WebP), `AndroidMediaCollector` (MediaStore/
  WorkManager/частичные права, контракт канала), `TlsCertificatePinning` (SHA-256,
  constant-time, ротация), Offline-галерея в UI. ⛔ нативный MediaStore/
  WorkManager/Keystore-плагин и 60 FPS на 30k на физическом Android.
- ✅ **Этап 2:** Rust-конвейер приёма `.sync-tmp` → BLAKE3 → atomic rename
  `/YYYY/MM/DD/hash.ext`, `.conflict-copy`, resume-план, token bucket, WoL,
  TLS pinning; Dart-сервисы/тесты. ⛔ кнопочный Rust-сервер по требованию
  (HTTP/3 QUIC/HTTP/2 TLS 1.3/mDNS/iroh), 10 ГБ soak и Android-клиент.
- ✅ **Этап 3:** `PowerScheduleEngine`/`PowerServiceController`/
  `OneClickPowerSetup` (cron/interval/one-time, 5–960 мин, SMART_SYNC_WITH_CAP
  grace 3 мин/активность до потолка, FIXED_WINDOW, STAY_AWAKE, S4/S0-S3/S5,
  UserActivityGuard 10 мин/60 с/+30 мин, BatteryGuard <20% → S4, профили
  Дом/Работа/Поездка, KV-флаги) + Windows-раннер `powerGetStatus`,
  `powerGetLastInputMs`, `powerSetThreadExecutionState`, `powerGetPlatformRole`,
  `powerTransition` (confirmed/privilege checks), `powerApplyWakeTimer`/
  `powerCancelWakeTimer` (waitable timer), `powercfg /hibernate on`/RTCWAKE в
  адаптере. ⛔ реальная служба Session 0 (`ITaskService WakeToRun`,
  PowrProf RTCWAKE, footprint <10 МБ) и сквозной S4→wake цикл на железе.
- ✅ **Этап 4:** `TelegramBridgeService` + `telegram_crypto.dart` (BIP-39 2048,
  PBKDF2-HMAC-SHA512, HKDF-SHA256 k_media/k_index/k_control/k_ai_vault,
  ChaCha20-Poly1305, padding, AAD, BLAKE3), `ReplayGuard` (±300 с, seq/nonce),
  `TelegramRateLimiter` (FLOOD_WAIT, 30 ГБ/сутки, KV), 5 топиков, очередь
  `sync_queue_tg` с resume/retry, `TelegramSessionStore` (AES-GCM, бэкап
  PBKDF2 ≥100k), `NativeTelegramTransport` (контракт канала к grammers),
  Telegram-раздел UI. ⛔ реальный MTProto-клиент grammers/API ID/аккаунт и
  передача 2 ГБ на устройстве (без согласия сетевые вызовы запрещены).
- ✅ **Этап 5:** int8-векторы/поиск/инкрементальная синхронизация/переиндексация,
  лица/DBSCAN/NMS, превью WebP/качество/дедуп/FFmpeg-контракт, аннотации
  `ai_asset_annotations`. ⛔ реальный `ort` DirectML/CUDA и модели
  SigLIP/SCRFD/ArcFace (≤35 мс/30k <50 мс на GPU), FFmpeg-бинарь.
- ✅ **Этап 6:** `PrivacyGate` (STRICT_LOCAL блокирует облако/Telegram,
  SANITIZED_CLOUD чистит EXIF/GPS/XMP, ресайз 1024, `[MASKED]` для паспорта/
  карт Luhn/телефона/email/СНИЛС/ИНН, FULL_CLOUD только consent+явное действие,
  аудит без секретов), `AiRouterEngine` (14 провайдеров, Gemini Flash/Flash-Lite/
  Gemma 4 по умолчанию, SSE/NDJSON, fallback 429/5xx/сеть с сохранением
  истории, rate-limit, health/latency/tokens, ключи только в SecretStore,
  экспорт без ключей, Ollama/LM Studio discovery, каталог/VRAM 6 ГБ/32 ГБ/NVMe,
  Telegram-бот адаптер с debounce 2.5 с), `AskGalleryService` (SigLIP-поиск +
  VLM + карточки/стриминг/сессии; добавлен локальный HashingTextEmbedder
  fallback), `DocRadarService`/`SnapVaultService` (классы/OCR/JSON/30 дней),
  `AutoCuratorService`, `VideoAnalysisService`, AI-центр/ассистент/очистка UI.
  ⛔ реальные API-ключи, GPU-модели, MTProto-бот и Qwen2.5-VL-7B без OOM на
  железе; офлайн SigLIP-эмбеддер заменён лексическим fallback до ONNX-модели.
- ✅ **Этап 7:** `VoiceScreenAgent` (PTT-машина состояний, wake word/Silero VAD/
  whisper/sherpa/Piper/WinRT контракты, STT Groq/Gemini + fallback, xcap/UIA/
  Set-of-Mark/DPI, remote/local VLM, enigo `InputExecutor`, системные команды
  без shell, Kill-Switch Esc×3/Ctrl+Shift+Esc/резкое движение, DangerClassifier
  - DualConfirmation голос+окно с таймаутом=отказ, ScreenPrivacyGate чёрный
    список окон, remote control Ed25519/anti-replay/rate-limit) + UI PTT.
    ⛔ реальные xcap DXGI/UIA/enigo/микрофон/динамик и <1 с на устройстве.
- ✅ **Этап 8:** `ScreenRecallService` (дедуп кадров, WebP/JPEG + AVIF-канал с
  fallback, encryption store/index, retention 7–14 дней, blacklist, Panic Lock),
  `MeetingScribeService` (2 канала, WASAPI-контракт, STT Process/OpenAI,
  протокол тезисы/задачи/сроки, DocRadar-экспорт, шифрованное хранилище),
  `KvmService` (xcap/NVENC-MF/MediaCodec/iroh QUIC контракты, бюджет <150 мс,
  профили/деградация, Privacy Curtain, сенсорный ввод, сессии), `Continuity-
ClipboardService` (Win32/Android адаптеры, E2EE mDNS/iroh/Telegram, фильтр
  паролей/карт/CVV/OTP/ключей, затирание 30 с, история 200 AES-256-GCM),
  `VisualRpaService` (запись rdev+UIA, JSON v1, воспроизведение ≤2 с/шаг,
  0 токенов LLM, Kill-Switch), `TripGuardService`/`HotFolderService` (пороги/
  тревоги #control/Panic Lock/hot folders), `SelfUpdaterService` (GitHub
  Releases, Ed25519+existing public key, SHA-256, атомарная замена Windows/
  откат/журнал, Android-контракт, zip-slip защита), `ProModulesController`
  (KV без секретов, 7 модулей, общий Panic Lock), `SmartCleanupService`,
  раздел ПРО UI. ⛔ реальные WASAPI/DXGI/NVENC/iroh/WinRT/notify/sysinfo/
  self_replace и Android-установщик на физическом устройстве.
- ✅ **Наследие v4.0.0:** `_MediaPreviewDialog._initVideo` (синхронные ошибки/
  dispose, экран ошибки + «Повторить», инъекция фабрики), `_RouterTokenBucket`
  (виртуальное время/лимит 10k итераций), `DeviceCallPermissionGate` (один
  запрос статуса, инъекция платформенных веток), `NativeBridge.ProcessRunner`,
  SFTP ProxyJump (до 5 прыжков, host key на каждом, секреты только в
  SecretStore, `docs/BACKUP.md`), `DeviceGeofenceProvider` (consent, кэш/TTL,
  без координат), Android FGS звонка `camera|microphone`, динамическая
  launcher-иконка (`activity-alias` classic/teal/dark), OEM JobScheduler/
  boot-receiver/подсказки/настройки, `GeofenceProvider` в правилах, JS-тесты
  расширения в CI, обновлённый `tool/dev_check.ps1`, `docs/DEV_SETUP.md`,
  instrumented-тесты (`V2PermissionsAndServicesTest`, `V2ForegroundIconOemTest`)
  в исходниках. ⛔ Windows Authenticode/MSIX-сертификат, физический E2E,
  production TURN/relay, публикация расширения, Android instrumented на
  устройстве, MSVC Build Tools локально (среда без MSVC; тесты/сборки — CI).
- ✅ **Безопасность/совместимость:** schema v12 аддитивна, старые клиенты v4.0
  работают в LAN; обновлены `docs/THREAT_MODEL.md` (новые активы/угрозы),
  `docs/E2E_CHECKLIST.md` (ручные сценарии v2.0 и блокеры), `docs/DEV_SETUP.md`,
  `docs/ADR-002-lansync-v2-native-core.md`, `docs/DONORS.md`; секреты не
  логируются и не пишутся в KV; `secret_scan`/`osv_audit`/`dependency_audit`/
  `l10n_scan` в CI и `dev_check.ps1`; CI добавлены job `rust-core` и шаг
  JS-тестов расширения.
- **Итоги проверок (30.12.2026):** `flutter analyze --no-pub` — 0 issues;
  `dart format`; `flutter test --no-pub --coverage` — **1484 passed, 4 skipped,
  0 failed**; покрытие **75.6%** исходный код / **85.1%** бизнес-логика /
  **69.5%** сырой lcov (гейт `--min 85 --min-overall 75` пройден; цель 80/90
  не достигнута — зафиксировано честно); Rust — **283 теста**, clippy/fmt
  зелёные; `l10n_scan`/`secret_scan` — 0; `dependency_audit`/`osv_audit` — OK
  (0 уязвимостей); локальные Python/Node в продукте не используются (Node
  только для JS-тестов расширения в CI). Версия релиза — `5.0.0+34`.

### 0. Жёсткие ограничения и архитектурные решения v2.0

- ⬜ **Запрет внешних сред исполнения:** никакого Python (включая PyInstaller/
  embedded), Node.js/Electron, Docker Desktop и WSL2 в продукте, сборке моделей
  и фоновых службах; только нативные Rust/C/C++/Kotlin/Flutter-бинарники и FFI.
- ⬜ **Zero-Knowledge E2EE:** локальные медиа-индексы, метаданные и векторы
  шифруются (SQLCipher + ChaCha20-Poly1305/AES-256-GCM); ключи — через
  `crypto_namespace: "lansync"`/HKDF из мастер-ключа, в standalone —
  из мастер-пароля/24 слов BIP-39; секреты не логируются и не попадают в KV.
- ⬜ **Privacy Gate для AI:** каждый исходящий промпт/изображение проходит
  детерминированный шлюз `STRICT_LOCAL` / `SANITIZED_CLOUD` / `FULL_CLOUD`
  (белый список директорий, EXIF/GPS/XMP, масштаб 1024px, PII-маскирование,
  аппаратная блокировка облака/ботов для `STRICT_LOCAL`).
- ⬜ **Без дополнительного оборудования:** питание ПК — только Win32
  (`Session 0 Service`, `PowrProf.dll`, `ITaskService`, ACPI S0/S4, WoWLAN),
  без реле, умных розеток и аппаратных KVM.
- ⬜ **Аддитивность:** переиспользовать существующие mDNS-discovery,
  чанковую докачку/backpressure, E2EE (`SecureConnection`), биометрию/Vault,
  relay/TURN, бэкапы 3-2-1, медиа-галерею/EXIF, правила, чат/звонки, CI/релизы;
  новые Rust-компоненты подключать через адаптеры, не ломая текущие протоколы.
- ⬜ **Интеграция с OmniCore (Module SDK):** контракт `packages/omnicore_sdk`,
  `ModuleManifest` с `module_id: "lansync"`:
  `crypto_namespace: "lansync"`, `telegram_topics: [#inbox_media, #index_sync,
#on_demand, #control, #ai_chat]`, `privacy_default: STRICT_LOCAL` для
  «Документы/Личное/Семья» и `SANITIZED_CLOUD` для обычных фото,
  `ai_slot_request` P2_BACKGROUND с уступкой VRAM при KVM/голосовом агенте.
  В режиме хоста модуль не запускает вторую службу Session 0 и не захватывает
  эксклюзивно VRAM/микрофон/экран; в **Standalone** встраивает автономные
  реализации слоёв 3–6.6 (питание, AI-роутер, Telegram, голосовой агент,
  экосистема ПРО) по этому же ТЗ.
- ⬜ **Единая схема идентичности/ключей:** master DEK OmniCore или локальный
  мастер-секрет standalone; миграция существующего Vault/БД LAN Sync без потери
  данных; версия схемы и миграции Drift/нативной SQLCipher-БД.

### 1. Наследие v4.0.0 — остатки, которые нужно закрыть до/параллельно v2.0

#### 1.1 P0 — внешние блокеры и приёмка

- ⛔ **Windows Authenticode/MSIX-подпись:** реальные `WINDOWS_CERT_PFX_BASE64`/
  `WINDOWS_CERT_PASSWORD` (и Publisher-сертификат для MSIX), подпись EXE/
  установщика/MSIX, проверка SmartScreen/обновления/отката на чистом профиле;
  обновить `docs/WINDOWS_SIGNING.md`.
- ⛔ **Физический E2E Windows↔Android:** 3+ устройства (роли/метки, адресная
  отправка, отзыв, офлайн-очередь); облако Wi-Fi↔LTE, докачка, лимиты/квитанции,
  kill switch, relay без валидного токена; видеозвонок 1:1 с реальными камерой/
  микрофоном/динамиком, PiP, ICE restart, TURN, foreground Android 14–16;
  Chat 3.0 и групповые ключи (3+ участника, ротация/исключение); медиа-галерея
  без EXIF; расширение 2.0.0 в Chrome/Edge и passkey assertion; OEM-профили
  Xiaomi/Huawei/Samsung; SFTP 512 МиБ/инкременты на реальном NAS; in-app
  обновления Windows/Android. Заполнить `docs/E2E_CHECKLIST.md`.
- ⛔ **Production TURN/relay:** домен/TLS, деплой Docker/systemd, `/health` и
  метрики, хранение/ротация `--auth-public-key`, проверка NAT/CGNAT и Wi-Fi↔LTE,
  отсутствие открытого текста/токенов в логах; обновить `docs/RELAY.md`.
- ⛔ **Браузерное расширение:** упаковка/публикация Chrome Web Store/Edge
  Add-ons, проверка CSP/разрешений, passkey assertion на реальных RP.

#### 1.2 P1 — функциональные остатки v4.0.0

- ⬜ **`GeofenceProvider` production:** Android Geofencing/WorkManager, Windows
  (по возможности), хранение только zoneId/метки без координат, consent,
  тесты входа/выхода и ручная проверка.
- ⬜ **Android foreground-служба видеозвонка:** запуск/остановка FGS типов
  `camera|microphone` с уведомлением Android 14–16, сворачивание/блокировка/
  убийство процесса; instrumented/ручной тест.
- ⬜ **Динамическая launcher-иконка Android** (если требуется продукту):
  `activity-alias`/смена иконки по стилю; сейчас только внутриприложенческий
  стиль значков.
- ⬜ **SFTP ProxyJump/jump host:** цепочка SSH/bastion с проверкой host key на
  каждом прыжке, CI-тест с двумя SSH-серверами, `docs/BACKUP.md`.
- ⬜ **In-app обновления на устройствах:** Android permission/FileProvider/
  установка APK поверх; Windows атомарная замена/перезапуск/откат; E2E и
  `docs/UPDATES.md`.
- ⬜ **OEM-фон:** WorkManager/периодические задачи и автозапуск на Xiaomi/
  Huawei/Samsung, экран/подсказки battery exemption.

#### 1.3 P2 — баги, техдолг, CI и тесты

- ⬜ Исправить возможное зависание `_MediaPreviewDialog._initVideo` при
  синхронном исключении `VideoPlayerController.initialize()` (dispose не должен
  блокировать обработку ошибки), добавить тест экрана ошибки видео.
- ⬜ Защитить `_RouterTokenBucket.consume` от зацикливания при «замороженных»
  часах/`sleep`, не сдвигающем время (лимит итераций/дедлайн + тест).
- ⬜ Убрать двойной запрос `Permission.camera.status` в
  `DeviceCallPermissionGate.hasPermissions`; добавить платформенные тесты
  Android/iOS-веток разрешений.
- ⬜ Сделать запуск PowerShell/процессов в `NativeBridge` инъектируемым
  (`ProcessRunner`), убрать зависимость тестов от реального PowerShell.
- ⬜ Добавить в CI JS-тесты расширения `node --test browser_extension/test/*.test.mjs`
  (сейчас только вручную); включить в `tool/dev_check.ps1` `secret_scan`,
  `dependency_audit`, `osv_audit`, JS-тесты и coverage gate при наличии MSVC.
- ⬜ Актуализировать `docs/DEV_SETUP.md`: заменить устаревшие `--min 80
--min-overall 70` и цифры v3.9.0 на актуальные `--min 85 --min-overall 75`,
  76.8%/87.0% и 1098 passed/4 skipped в CI; обновить E2E-итоги v4.0.0.
- ⬜ Поднять покрытие до цели v2.0: **≥80% исходного кода и ≥90% бизнес-логики**;
  закрыть слабые места (`sync_engine` ~72%, `sftp_target` ~71%, `android_background_service`
  ~6%, `windows_tray_service` ~6%, `db_encryption` ~8% требует SQLCipher/MSVC,
  `wifi_direct_service` ~5%, `auto_sync_coordinator` ~2%, `notification_mirror`
  ~33%) и UI (`app_shell` ~6%, `call_screen` ~18%, `vault_totp_tab` ~25%,
  `vault_passwords_tab` ~30%, `vault_edit_dialogs` ~29%, `devices_security_screen`
  ~38%, `automation_rules_section` ~50%, `dashboard_screen` ~63%,
  `remote_browser_dialog` ~62%); Android instrumented-тесты permission/FGS/
  notification/autostart и Windows smoke на чистом профиле.
- ⬜ Установить MSVC Build Tools локально и закрепить запуск `flutter test`
  с SQLCipher-hooks без временного отключения `hooks:`.

### 2. Этапы реализации v2.0 и Stop-Gates

#### Этап 0. Каркас Rust/Flutter, OmniCore SDK и миграционная стратегия

- ⬜ Монорепозиторий/пакеты: Rust workspace (`lansync_core`, `lansync_storage`,
  `lansync_net`, `lansync_power`, `lansync_tg`, `lansync_vision`, `lansync_ai`,
  `lansync_agent`, `lansync_pro`), Flutter-плагины через
  `flutter_rust_bridge` v2 + cargokit; сборка Windows x64/Android ARM64 без
  Python/Node/Docker/WSL2.
- ⬜ Контракт `packages/omnicore_sdk`: `ModuleManifest` (`module_id: lansync`,
  crypto namespace, topics, privacy defaults, `ai_slot_request` P2), интерфейсы
  `CoreHost`/`PowerHost`/`VramOrchestrator`/`AiRouter`/`TelegramTransport`/
  `VoiceHost` с двумя реализациями: адаптер к OmniCore и standalone-встройка.
- ⬜ Выбор схемы данных: расширение существующей SQLCipher/Drift-БД (новая
  версия схемы + миграция) или отдельная шифрованная медиа-БД с общим ключом;
  статическая сборка `sqlite-vec` с SQLCipher через build hooks; решение по
  int8-векторам (см. раздел 3) и бэкапу/экспорту ключей.
- ⬜ Rust-модули хеширования/чанкования: BLAKE3 SIMD (AVX2/AVX-512), FastCDC
  (min 512 КиБ/avg 2 МиБ/max 8 МиБ), zstd (уровень 3/адаптивно 1 при CPU >80%),
  бенчмарки и ffе-безопасность; обёртки для Dart/Flutter.
- ⬜ ADR v2.0: границы модуля, миграция с v4.0.0, угрозы, лицензии моделей,
  формат данных, совместимость со старыми клиентами.
- **Stop-Gate 0:** собираются Windows x64 и Android ARM64; `flutter analyze`/
  `cargo test`/`clippy` зелёные; SDK-контракт и standalone-заглушки проходят
  контрактные тесты; миграция существующей БД v11+ не теряет данные.

#### Этап 1. Offline-First кэш Android (24/7 при выключенном ПК)

- ⬜ SQLCipher-БД Android (AES-256, ключ в Android Keystore), виртуальные
  таблицы `sqlite-vec`, int8-эмбеддинги 128/192 байта (512/768-dim), оценка
  объёма ~660 МБ на 30 000 ассетов (метаданные ~45 МБ, лица/векторы ~75 МБ,
  превью WebP/AVIF 360px q75/q60 ~540 МБ).
- ⬜ `TieredStorageManager`: Tier 0 pinned (оригиналы постоянно, `is_pinned=1`),
  Tier 1 hot LRU (квоты 2/5/10/20 ГБ, порог 90%, вытеснение только при
  `synced_verified=1` по BLAKE3), Tier 2 cold (превью+вектор, запрос оригинала
  по QUIC/mDNS → iroh → ветка Telegram `#on_demand`).
- ⬜ Генератор WebP/AVIF-превью (360px), SIMD-масштабирование/libvips/image,
  видео-превью/4-секундные animated previews, кэш метаданных и таймлайн.
- ⬜ Android Background Collector: WorkManager (≥15 мин, backoff, зарядка/
  unmetered Wi-Fi), ContentObserver MediaStore.Images/Video, обработка
  `READ_MEDIA_IMAGES/VIDEO` и `READ_MEDIA_VISUAL_USER_SELECTED` (без падения,
  Intent на запрос прав при следующем открытии), сегрегация Screenshots/
  документов по MIME/EXIF для SnapVault/DocRadar.
- ⬜ Защита сети: проверка SHA-256 fingerprint TLS-сертификата хоста при mDNS
  handshake против captive-portal spoofing; офлайн-режим без ПК.
- ⬜ UI Flutter: виртуализированный таймлайн/галерея на 30 000 элементов
  (60 FPS при быстром скролле), состояние pinned/hot/cold, offline-баннеры,
  ручной pin/unpin и лимиты квот.
- **Stop-Gate 1:** сборка Windows x64 + Android ARM64; таймлайн 60 FPS на
  30 000 превью Android; кэш укладывается в ~660 МБ; файл SQLCipher без ключа
  даёт `file is not a database`; тесты вытеснения LRU и pinned-защиты.

#### Этап 2. Кнопочный медиа-сервер и сетевой транспорт (ПК)

- ⬜ Rust-сервер по требованию: в выключенном состоянии 0% CPU/0 байт RAM
  (процесс не запущен/выгружен, порты закрыты), подъём <100 мс из трея/GUI/
  внешнего триггера/окна питания; IPC с session-0 службой.
- ⬜ Транспорт: HTTP/3 QUIC (`axum` + `quinn`, мультиплексирование без HOL),
  резерв HTTP/2 TLS 1.3 с динамическим pinning ключа Android-клиентом,
  mDNS `_lansync._tcp.local` (`mdns-sd`), P2P `iroh` (STUN/DERP hole punching
  без VPS/UPnP).
- ⬜ Конвейер приёма/передачи: BLAKE3, FastCDC, zstd, временный каталог
  `.sync-tmp/` → проверка полного BLAKE3 → атомарный `rename` в
  `/YYYY/MM/DD/hash.ext`; `.conflict-copy` при коллизиях/изменении метаданных;
  докачка и транзакционный откат при обрыве.
- ⬜ Интеграция с Android-клиентом: discovery, pinning, докачка, очередь
  `#on_demand`/Telegram, статус передачи в существующем UI/центре передач.
- **Stop-Gate 2:** холодный старт сервера <100 мс; потоковая передача 10 ГБ по
  LAN без утечек памяти и с совпадением BLAKE3; Android 14–16 background worker
  работает при частичных правах `READ_MEDIA_VISUAL_USER_SELECTED` и корректно
  деградирует без прав.

#### Этап 3. Автономное управление питанием ПК (Windows Session 0)

- ⬜ `LanSyncPowerService` на Rust (`windows-service`, LocalSystem, Session 0,
  без интерактивного логина, footprint <10 МБ ОЗУ); в OmniCore-режиме —
  адаптер к `OmniCoreHostService`, в standalone — полноценная служба.
- ⬜ `OneClickPowerSetup`: установка/запуск службы, `PowrProf.dll`
  (`SUB_SLEEP → RTCWAKE=1` для `GUID_TYPICAL_POWER_SAVINGS`), `powercfg /hibernate
on` (full), `ITaskService` с `WakeToRun=TRUE`, диагностика `PowerPlatformRole`,
  ACPI S0 Low Power Idle/S4, WoWLAN Magic Packet.
- ⬜ Триггеры: Cron/Calendar/интервал/разовое окно, WoWLAN Magic Packet,
  лимит `active_duration_minutes` 5 мин–16 ч.
- ⬜ Политики: `SMART_SYNC_WITH_CAP` (очередь пуста grace 3 мин → досрочный
  выход; активный трафик продлевает до потолка), `FIXED_WINDOW`, `STAY_AWAKE`;
  целевые состояния Hibernate S4 (по умолчанию), Sleep S0/S3, Shutdown S5.
- ⬜ Тихий wake без дисплея: `SetThreadExecutionState(ES_CONTINUOUS |
ES_SYSTEM_REQUIRED)`, без `ES_DISPLAY_REQUIRED`.
- ⬜ `UserActivityGuard`: `WTSGetActiveConsoleSessionId`/`GetLastInputInfo`,
  ввод за последние 10 минут отменяет автовыключение; за 60 сек toast/диалог
  «Отменить / Продлить на 30 мин», сброс таймера при вводе.
- ⬜ `BatteryGuard`: `GetSystemPowerStatus`, при АКБ <20% — заморозка задач и
  принудительный S4; энергопрофили «Дома/Работа/Поездка» (в OmniCore — из хоста,
  standalone — локальные).
- **Stop-Gate 3:** footprint <10 МБ; сквозной цикл S4 → wake по RTC → сессия
  синхронизации → Hibernate по `SMART_SYNC_WITH_CAP`; `UserActivityGuard`
  отменяет сон при движении мыши за 60 сек до конца окна; логи без секретов.

#### Этап 4. E2EE Telegram-мост (Rust MTProto, grammers)

- ⬜ Нативный MTProto 2.0 клиент на `grammers` + rustls (без Python/Bot API),
  пользовательский аккаунт, загрузка/скачивание чанков до 2–4 ГБ; хранение
  сессии в защищённом хранилище, FLOOD_WAIT/сетевые ретраи.
- ⬜ Закрытая супергруппа с форумами: `#inbox_media`, `#index_sync`,
  `#on_demand`, `#control`, `#ai_chat`; топология, права, ротация/восстановление.
- ⬜ Криптография: BIP-39/мастер-пароль → HKDF-SHA256 →
  `k_media`, `k_index`, `k_control`, `k_ai_vault`; ChaCha20-Poly1305
  (ring/chacha20poly1305), чанки 16–32 МБ, случайный padding кратно
  фиксированному блоку (скрытие типа/размера), шифрование имён/метаданных.
- ⬜ Anti-replay: `seq_no`, nonce, UTC ±300 сек; устаревшие/просроченные
  команды игнорируются; токен-бакет против `FLOOD_WAIT`, суточный лимит 30 ГБ
  (настраиваемый), очередь `sync_queue_tg` (PENDING/UPLOADING/COMPLETED/FAILED,
  retry/ошибки).
- ⬜ Интеграция с Android/ПК: фоновая загрузка `#inbox_media`, `#index_sync`
  снапшоты БД/векторов, `#on_demand` заказы оригиналов, `#control` heartbeat/
  battery/статусы, `#ai_chat` входящие/исходящие сообщения; UI статуса/очереди.
- **Stop-Gate 4:** зашифрованный файл 2 ГБ передаётся через MTProto в закрытый
  топик, расшифровывается на смартфоне с совпадением BLAKE3; обрыв связи
  возобновляет передачу с чанка без перезагрузки файла; повтор старого
  `seq_no`/просроченной команды отклоняется; лимит/бэкофф работают.

#### Этап 5. Локальный компьютерный интеллект (ort DirectML/CUDA)

- ⬜ `ort` с провайдерами DirectML/CUDA/CPU (FP16/INT8, rayon fallback),
  модели: SigLIP/Multilingual-CLIP, SCRFD 640×640 NMS IoU 0.4, ArcFace
  (512 float, L2-нормализация), инкрементальный DBSCAN (cosine 0.62).
- ⬜ Генерация медиа-производных: WebP/AVIF пакетно (rayon/SIMD/libvips/image),
  видеопревью/4-секундные клипы через FFmpeg с NVDEC/DXVA2; контроль качества
  (Laplacian Variance/резкость/открытые глаза), дедупликация серий.
- ⬜ Интеграция в `sqlite-vec`: запись int8-векторов и лиц, поиск по 30k
  ассетов, инкрементальная синхронизация векторов с Android, переиндексация
  при смене модели/повреждении.
- ⬜ `ai_asset_annotations` (caption_ru, OCR, detected_category, structured_json,
  quality_score, provider_id) и пайплайн инкрементальной обработки очередей.
- **Stop-Gate 5:** инференс одного изображения на GPU DirectML/CUDA ≤35 мс;
  векторный поиск по 30 000 элементов `sqlite-vec` <50 мс; качество
  кластеризации лиц подтверждено на контрольной выборке; OOM/деградация на
  CPU обрабатываются без потери очереди.

#### Этап 6. Гибридный AI-оркестратор `AiRouterEngine`, Privacy Gate и AI-UI

- ⬜ Rust-крейт `lansync_ai`: трейт `AiProvider`, стриминг SSE, `tokio`-очереди,
  единый формат запроса/ответа (текст/изображение/аудио/видео), счётчики
  latency/tokens/ошибок, rate-limit и health-статусы.
- ⬜ Облачные провайдеры (по умолчанию Google Gemini Flash/Flash-Lite, Gemma 4):
  Gemini API Free Tier (REST SSE `streamGenerateContent`, 1M контекста);
  OpenAI-совместимые Groq Free, Cerebras Free, OpenRouter `:free`,
  Cloudflare Workers AI, SambaNova/NVIDIA NIM/OVHcloud, Custom OpenAI-Compatible
  (DeepSeek/xAI/self-hosted vLLM); ключи только в защищённом хранилище.
- ⬜ Локальные провайдеры: `mistral.rs` (GGUF/UQFF/ISQ, CUDA/DirectML, VLM),
  `llama.cpp` (GGUF Q4_K_M, гибрид 6 ГБ VRAM + 32 ГБ RAM + NVMe mmap),
  автообнаружение Ollama `127.0.0.1:11434` и LM Studio `127.0.0.1:1234`;
  менеджер моделей (Qwen2.5-VL-7B/Qwen3-VL-4B, Qwen3-8B/Qwen2.5-7B,
  Gemma-3-12B, Android Qwen3-1.7B/Gemma-3-4B), проверка VRAM/RAM и докачка.
- ⬜ `TgBotAiAdapter` на grammers: отправка запроса боту, ожидание
  `UpdateNewMessage`/`UpdateEditMessage`, debounce 2.5 сек/стоп-символ,
  очистка служебных кнопок, таймауты, привязка @username/префиксов/команд;
  встроенный бот в `#ai_chat`; архитектурный референс `tg-ai-companion`.
- ⬜ `Privacy Gate`: `STRICT_LOCAL` (аппаратный/кодовый запрет сетевых вызовов
  для директорий «Документы/Личное/Семья»), `SANITIZED_CLOUD` (полное удаление
  EXIF/XMP/GPS/устройства, ресайз до 1024px, regex/эвристики PII → `[MASKED]`),
  `FULL_CLOUD` (только явное действие пользователя); аудит-журнал без секретов.
- ⬜ Прикладной AI-функционал: «Спроси свою галерею» (SigLIP-поиск + VLM-ответ,
  карточки ассетов, бейдж провайдера, стриминг); DocRadar/SnapVault (классы
  квитанция/чек/пароль/документ/рецепт/мем, OCR + JSON, автоудаление временных
  скриншотов 30 дней); авто-куратор (дубли/серии, лучший кадр, размытые/тёмные);
  анализ видео (I-frames + саммари).
- ⬜ UI Flutter: «AI-центр и Провайдеры» (ключ Gemini, проверка квоты/пинга,
  ReorderableListView Fallback Chain, статусы провайдеров, менеджер моделей,
  Ollama/LM Studio, Telegram-боты, матрица Privacy Gate); «AI-помощник галереи»
  (чат со стримингом/карточками, «Умная очистка»: дубли/серии, размытые,
  скриншоты с таймерами).
- **Stop-Gate 6:** unit-тест `STRICT_LOCAL` блокирует облако/ботов; тест
  `SANITIZED_CLOUD` подтверждает отсутствие EXIF/GPS и `[MASKED]` для паспорта/
  карты/телефона; при 429/сетевой ошибке Gemini запрос бесшовно уходит в
  Groq/OpenRouter/локальную модель с сохранением сессии; Qwen2.5-VL-7B Q4_K_M
  на 6 ГБ VRAM работает без OOM; цикл «запрос → ответ» через MTProto-бота
  проходит без Python.

#### Этап 7. Голосовой AI-помощник и управление экраном ПК

- ⬜ Голосовой контур: Push-to-Talk (`Alt+Space`), кнопка ПК/Android,
  wake word `openWakeWord` (ONNX/ort); STT — Gemini Free/Groq
  whisper-large-v3-turbo или офлайн `whisper-rs`/`sherpa-rs` + Silero VAD;
  TTS — Piper/Sherpa ONNX (русские голоса) или WinRT Speech Synthesis (SAPI/
  OneCore), низкая задержка.
- ⬜ Зрение экрана: `xcap` (DXGI Desktop Duplication <15 мс, мультимониторы),
  `uiautomation-rs` (дерево элементов Win32 UIA), Set-of-Mark сетка + VLM
  (Gemini Flash/Computer Use, OpenRouter :free VLM, локально UI-TARS-1.5-7B
  Q4_K_M / Qwen2.5-VL-7B через mistral.rs/llama.cpp).
- ⬜ Исполнитель действий `enigo` (мышь, клики, скролл, ввод кириллицы,
  горячие клавиши), запуск программ/окон/системных команд (папки, окна,
  громкость, таймеры сна/гибернации).
- ⬜ Безопасность: Kill-Switch (Esc×3, Ctrl+Shift+Esc, резкое движение мыши),
  подтверждение опасных действий (удаление, отправка, пароли, оплата, админ-
  команды) голосом + окном; Privacy Gate экрана — чёрный список менеджеров
  паролей/банков/STRICT_LOCAL/DocRadar, облако запрещено, только локальный VLM;
  удалённое голосовое управление с Android через iroh/`#control` + отчёт/скриншот.
- **Stop-Gate 7:** офлайн- и облачное распознавание русской речи <1 сек;
  точный клик по кнопке через UIA + enigo; Kill-Switch мгновенно прерывает
  сценарий; окна с паролями/банками не уходят в облачный API и обрабатываются
  только локально.

#### Этап 8. Расширенный нативный пакет «Экосистема ПРО» (7 модулей)

- ⬜ **Local Screen Recall:** `xcap` каждые 3–5 сек только при изменении кадра
  (`img_hash`), WebP/AVIF, локальный OCR + Tantivy/`sqlite-vec` в SQLCipher,
  кольцевой буфер 7–14 дней, чёрный список окон, Panic Lock-зачистка.
- ⬜ **Meeting & Call Scribe:** WASAPI Loopback (`wasapi`/`cpal`) в 2 канала
  («Я» + «Собеседники»), расшифровка whisper-rs/sherpa-rs или Gemini/Groq,
  структурированный протокол (тезисы/задачи/сроки), экспорт в DocRadar.
- ⬜ **Zero-Lag KVM:** xcap DXGI → NVENC/Media Foundation H.264/HEVC → iroh P2P
  QUIC → Android, сенсорный ввод через enigo, Privacy Curtain (чёрный экран ПК).
- ⬜ **Continuity Clipboard:** `arboard`/Win32 `AddClipboardFormatListener` +
  Android ClipboardManager, E2EE mDNS/iroh/Telegram, синхронизация текста/ссылок/
  таблиц/скриншотов, фильтр паролей/карт/кодов (затирание через 30 сек),
  шифрованная история последних 200 копирований.
- ⬜ **Visual RPA:** запись `rdev` + `uiautomation-rs` (ID элементов) в JSON,
  воспроизведение `enigo` по кнопке/голосу за 2 сек, 0 токенов LLM.
- ⬜ **Trip Guard / телеметрия / горячие папки:** `sysinfo` (CPU/GPU температуры,
  SMART NVMe, память, место, батарея, зависшие процессы), `notify` hot folders
  для индексации/OCR/пересылки в DocRadar/SnapVault, тревога в `#control` при
  несанкционированном включении/разблокировке, Panic Lock.
- ⬜ **Self-Updater:** GitHub Releases (`reqwest`), Ed25519 (`ed25519-dalek`),
  атомарная замена Windows-клиента/службы (`self_replace`) и Android APK по
  1 кнопке, откат при ошибке.
- **Stop-Gate 8 (Production Ready):** Screen Recall ротация/blacklist/Panic Lock;
  Meeting Scribe 2-канальная запись + протокол; KVM задержка <150 мс в LAN +
  Privacy Curtain; clipboard-фильтр не передаёт пароли/карты и затирает через
  30 сек; Visual RPA 2 сек/0 токенов; hot folders/Trip Guard срабатывают;
  Self-Updater проверяет Ed25519 и атомарно заменяет бинарники без блокировки ОС.

### 3. Данные и UI v2.0

- ⬜ Таблицы: `media_assets` (UUID, BLAKE3 unique, метаданные/EXIF, координаты,
  `tier_level` 0/1/2, `synced_local_pc`, `synced_tg`, `is_trashed`,
  `privacy_override`), `vec_clip_embeddings` (`vec0`, cosine; **согласовать
  int8-хранение 128/192 байта с DDL-примером float[512]** — зафиксировать
  int8-схему или двухслойное хранение), `face_clusters`, `face_detections`
  (bbox JSON, score, ArcFace blob), `ai_providers` (тип, endpoint/@bot,
  model_id, encrypted_api_key_ref, vision, privacy_level, priority/rate_limit),
  `ai_asset_annotations` (caption_ru, extracted_text, category, structured_json,
  quality, provider), `ai_chat_sessions`/`ai_chat_messages`,
  `power_schedules` (cron/interval, duration, policy, target_state),
  `sync_queue_tg` (asset/chunk/topic/status/retry/error).
- ⬜ Индексы/ограничения/миграции, каскадное удаление, шифрование всех
  текстовых/векторных полей, тесты миграции и экспорта/импорта без секретов.
- ⬜ UI (Flutter, Material 3, локализация ru/en/de/es, адаптив 320dp–4K,
  Semantics/accessibility): экраны AI-центра/провайдеров, «Спроси галерею»,
  «Умная очистка», настройки питания/OneClickPowerSetup, Offline-First галерея,
  Telegram-топики/статус моста, менеджер локальных моделей, Privacy Gate,
  голосовой помощник/Push-to-Talk, Pro-модули (Screen Recall, Scribe, KVM,
  Clipboard, Visual RPA, Trip Guard, Self-Updater).

### 4. Безопасность, приватность, совместимость

- ⬜ Обновить `docs/THREAT_MODEL.md`: новые активы (медиатека, векторы, лица,
  ключи Telegram, AI-сессии, screen recall, KVM, буфер), модели угроз
  (утечка через облако/бота, replay, spoofing, malicious model, prompt
  injection, Telegram-аккаунт, screen capture sensitive windows).
- ⬜ Zero-knowledge: ключи только в Keystore/SecretStore/мастер-DEK; логи и
  экспорт без BIP-39/токенов/паролей/координат; Panic Lock и очистка кэша.
- ⬜ Privacy Gate и consent: явное согласие на Telegram/облачные API,
  предупреждение о лимитах и передаче данных, белый список директорий,
  `STRICT_LOCAL` по умолчанию для sensitive-альбомов; запрет облака без
  явного разрешения; аудит-лог.
- ⬜ Совместимость: старые клиенты LAN Sync v4.0 продолжают работать в LAN
  (новые возможности v2.0 — опциональные capability/модули); миграция
  существующих Vault/чата/бэкапов/настроек; формат `.sync-tmp`/BLAKE3 не
  ломает текущий SHA-256-протокол без согласования версии.
- ⬜ Обновить `docs/RELAY.md`, `docs/BACKUP.md`, `docs/UPDATES.md`,
  `docs/PRIVACY_CLOUD.md`, `docs/DEV_SETUP.md`, `docs/E2E_CHECKLIST.md`,
  `README.md`, ADR v2.0.

### 5. Тестирование, CI и приёмка

- ⬜ Rust: unit/integration/clippy/rustfmt, property/fuzz для BLAKE3/FastCDC/
  zstd, crypto-векторы (HKDF/ChaCha20-Poly1305/BIP-39), SQLCipher+`sqlite-vec`
  (без ключа — ошибка), anti-replay/rate-limit, миграции.
- ⬜ Flutter: widget/unit/loopback-тесты новых экранов и мостов, golden/
  accessibility/локализация, офлайн-сценарии, 30k-виртуализация, Privacy Gate
  UI, ошибки/пустые/загрузочные состояния.
- ⬜ Нативные интеграции: Windows Session 0 service (реальный S4/ACPI в
  hardware-job), WASAPI Loopback, DXGI/xcap, UIA/enigo, NVENC/MF, Android
  WorkManager/MediaStore/Keystore/NDK, permission/foreground, iroh/QUIC/TLS
  pinning, MTProto test account/чат.
- ⬜ Производительность/надёжность: бенчмарки Stop-Gate 1–8, 10 ГБ LAN,
  2 ГБ Telegram, 30k поиск <50 мс, OCR/лица/видео, memory/VRAM профилирование,
  длительные soak-тесты питания/сети/моделей.
- ⬜ CI: Windows x64 + Android ARM64 сборки, Rust/Flutter тесты, JS-тесты
  расширения, secret_scan/OSV/SBOM/coverage gate, артефакты и подпись;
  hardware-тесты (GPU/Session 0/камеры/физические устройства) — отдельные
  nightly/ручные job'ы с фиксацией в E2E_CHECKLIST.
- ⬜ Definition of Done v2.0: все Stop-Gate 0–8 пройдены и подтверждены
  артефактами/логами; CI зелёный; `flutter analyze`/`cargo clippy` 0 issues;
  миграция v4.0.0 проверена; документация/ADR/threat model/E2E обновлены;
  релизные артефакты подписаны; известные ограничения и блокеры перечислены
  честно.

### 6. Риски и внешние блокеры v2.0

- ⛔ Нет в среде оборудования 6 ГБ VRAM/32 ГБ RAM/NVMe, физических Android
  14–16, Windows Session 0 admin-сессии, камер/микрофонов, второго ПК и
  внешнего TURN/relay — соответствующие Stop-Gate проверяются на целевом
  оборудовании, автотестами покрывается максимум достижимого.
- ✅ **Родительский репозиторий OmniCore найден (01.01.2027):** `D:\OmniCore` =
  `github.com/thodstein/OmniCore` (`c254551`): 25 Rust-крейтов, 68 Rust-тестов,
  Flutter SDK/theme/hub 6/4/1, `OmniCoreHostService` собирается; живой
  IPC-прогон (pipe `\\.\pipe\OmniCoreHost_v1`) подтвердил регистрацию модуля
  `lansync`, VRAM-аренды, `requestCryptoKey` (только fingerprint), `panicLock`
  и broadcast-уведомления. Блокер «нет OmniCore» снят; подробности —
  «План оставшихся работ после v7.0.0» §1.
- ⬜ **Сопряжение LAN Sync ↔ OmniCore:** OmniCore-сторона (KV/секреты, key
  material или host-side AEAD, `core.power.*`, `core.ai.*`, `core.telegram.*`,
  `core.voice.*`, `core.clipboard.*`, `core.pro.*`, события VRAM, persistent
  DEK/unlock, реальный Dart-клиент) — отдельный трек в репозитории OmniCore;
  LAN Sync-сторона (фикстуры/мапперы контракта v1.0, Dart IPC-клиент named
  pipe, адаптеры хостов, resolver режима) — трек L плана после v7.0.0; живой
  E2E и переключение `v2_services.dart` — отложено на «потом», после готовности
  обеих сторон. LAN Sync полностью работает без OmniCore (Standalone — основной
  полнофункциональный режим); при наличии OmniCore подключаются его общие
  функции экосистемы.
- ⛔ Telegram MTProto требует API ID/hash, пользовательского аккаунта и
  соблюдения ToS; риск FLOOD_WAIT/блокировки аккаунта, хранение сессии и
  резервное копирование ключей — обязательные тесты и предупреждения.
- ⛔ Модели/библиотеки (Qwen/Gemma/UI-TARS/SigLIP/SCRFD/ArcFace, ONNX Runtime
  DirectML/CUDA, FFmpeg, libvips, sqlite-vec, grammers/iroh) требуют загрузки,
  лицензионной проверки и нативной сборки под Windows x64/Android ARM64;
  без Python/Node часть пайплайнов нельзя собирать привычными скриптами.
- ⛔ Windows-сертификат Authenticode/MSIX, домен/TLS для relay/TURN,
  публикация расширения и физическая приёмка остаются внешними блокерами
  из раздела 1.1.
- ⬜ Риск роста размера БД/кэша/VRAM при 30 000+ ассетов и конкуренции
  моделей — бюджеты, лимиты, LRU/вытеснение, VRAM-арбитр P2 и мониторинг
  обязательны на каждом этапе.

## Доведение v3.9.0 (28.12.2026): backpressure v2, SFTP known_hosts/парольный IT, защита обновлений, OSV/SCA и покрытие

- [x] **Backpressure-окно v2 (п. 1.1)**: опциональная capability `flow: 1` в
      hello/hello_ack (`LanSyncProtocol.flowControlVersion`), получатель
      подтверждает обработанные байты кумулятивным `chunk_ack` после записи/
      распаковки чанка (`FileTransferReceiver`/`FilePushReceiver`), отправитель
      ждёт окно ≤ 16 МиБ (`SecureConnection.maxInFlightChunkBytes`), метрики
      `flowControlPaused/Resumed` и счётчики; старые пиры без `flow` работают без
      окна. Тесты `test/backpressure_v2_test.dart` (negotiation, ожидание ack,
      legacy-пир, timeout/cancel, медленный получатель).
- [x] **SFTP known_hosts и ротация (п. 1.3)**: `lib/core/backup/sftp_known_hosts.dart`
      разбирает plain/hashed (`|1|salt|hash`, HMAC-SHA1), wildcard `*`/`?`,
      отрицания `!`, порт `[host]:port`, пропускает `@cert-authority`/`@revoked`,
      выводит тип ключа и отпечаток `SHA256:...`. В форме SFTP — импорт из
      `known_hosts` (вставка/файл, поиск по host/port, выбор отпечатка) и
      подтверждение ротации при изменении сохранённого отпечатка (ручной ввод
      или импорт); TOFU по-прежнему отсутствует, отпечаток обязателен.
      Тесты `test/sftp_known_hosts_test.dart`, `test/backup_targets_ui_test.dart`.
- [x] **SFTP парольная авторизация в CI-IT (п. 1.4)**: `sftp-integration`
      включает `PasswordAuthentication yes`, создаёт пользователя `sftptest` и
      передаёт `LAN_SYNC_SFTP_IT_PASSWORD`; реальный OpenSSH-тест проверяет
      полный цикл по паролю и отказ неверного пароля (`auth`). ProxyJump/jump
      host остаётся на v3.10+.
- [x] **SFTP докачка `.part` и SHA-256 (часть п. 1.5)**: `SftpTarget.upload`
      использует стабильный `.<имя>.part`, докачивает с сохранённого смещения,
      перезаписывает при лишних байтах, сохраняет `.part` только при сетевом
      обрыве/таймауте и потоково считает SHA-256 файла на сервере до `rename`
      (несовпадение удаляет temp и отклоняет загрузку). Ограничение: полная
      потоковая передача 512 МиБ без буферизации и инкрементальные бэкапы не
      входят в v3.9.0 (v3.10.0, п. 1.5/2.2).
- [x] **Защита неподписанных обновлений (п. 1.8)**: legacy-манифест без
      Ed25519-подписи допускается только напрямую с GitHub по HTTPS, помечается
      `manifestSigned=false` и показывает явное предупреждение в UI/журнале/
      диалоге установки; Windows-файл без Authenticode-подписи допускается
      только при подписанном манифесте, иначе отклоняется; недействительная
      подпись/SHA-256/размер отклоняются с очисткой `.part`; откат
      (`prepareRollback`) проверяет подписанный манифест релиза. Тесты
      `test/update_mirror_v330_test.dart`.
- [x] **SCA/OSV и цепочка поставок (п. 2.6)**: `tool/osv_audit.dart` запрашивает
      OSV API батчами по hosted-пакетам `pubspec.lock` (без кода/секретов),
      поддерживает ретраи/тайм-ауты и валит CI при уязвимостях; шаг добавлен в
      `analyze-and-test` рядом с `dependency_audit.dart` и SBOM CycloneDX.
- [x] **Покрытие и диагностика (v3.9.0)**: локальный полный прогон — **755
      passed, 5 skipped, 0 failed**; покрытие **70.5%** исходный код без
      `*.g.dart` (31448/44581) и **80.5%** бизнес-логика (19827/24615), сырой
      lcov 65.4%; CI-гейт поднят до `--min 80 --min-overall 70`; добавлены
      тесты `v39_coverage_test.dart`, `v39_services_test.dart`,
      `v39_ui_interactions_test.dart` (QuickShare, PhotoBackup, Trash,
      Diagnostics) и `ci_v39_test.dart`; `l10n_scan` — 0 замечаний.
- **Открытые пункты (v3.9.x+)**: оставшиеся пункты v3.9.x (OEM-батарея,
  Share/Relay hardening), v3.10.0
  (потоковый SFTP/инкрементальные бэкапы, мультиустройство и выбор
  «кому/что/по какой сети», облако по мобильной сети в одно нажатие,
  галерея/правила/автозаполнитель), v3.11.0 (видеозвонок 1:1, Chat 3.0) и
  v4.0.0 требуют отдельных этапов; внешние блокеры (Windows-сертификат,
  физические устройства/камера/TURN-хостинг) и честные ограничения
  зафиксированы в README и `docs/E2E_CHECKLIST.md`.

## Доведение v3.8.0 (27.12.2026): SFTP-цели 3-2-1 и реальный OpenSSH-интеграционный тест

- [x] **SFTP-цели резервного копирования 3-2-1**: `BackupTargetKind.sftp` и
      `BackupTargetAuthType.privateKey`; адаптер `SftpTarget` + реальная
      `DartSshSftpSession` на `dartssh2 ^4.5.1` (SSH + подсистема sftp):
      `sftp://host[:port]` без пути/userinfo/query, папка относительным путём от
      домашней папки, пароль SSH или PEM-ключ (OpenSSH/PKCS#1 RSA/SEC1 EC,
      Ed25519/RSA/ECDSA) с опциональной парольной фразой, `probe` (stat),
      `list` (фильтр только `lan-sync-backup-*.lsyncbackup`, без папок/симлинков),
      `upload` во временный `.<имя>.part-<random>` + rename с очисткой при сбое,
      `download` (запрет симлинков/папок, лимит 512 МиБ по заявленному и
      фактическому размеру), идемпотентный `delete`, таймауты 20/30 с,
      ретраи только для сети/таймаута подключения.
- [x] **Проверка ключа сервера**: обязательный закреплённый отпечаток
      `SHA256:<43 base64>` в несекретном `hostKeyFingerprint`, нормализация
      префикса/паддинга, проверка формата/длины 32 байта; `onVerifyHostKey`
      сверяет UTF-8 отпечаток dartssh2 сравнением постоянного времени на каждом
      подключении, при несовпадении — отказ с сообщением о MITM без TOFU и без
      повторов; при смене ключа сервера отпечаток обновляется вручную.
- [x] **Секреты и модель**: `BackupTargetSecretFields.privateKey`/
      `privateKeyPassphrase`, `BackupTargetConfig.allowedSecretFields`
      (необязательная фраза не удаляется при пересохранении и очищается при
      смене типа авторизации), сырой режим для `password`/`privateKeyPassphrase`,
      trim для PEM, строгая валидация endpoint/порта/логина/отпечатка/
      `remotePath`, JSON без секретов; redaction ошибок от пароля, ключа и фразы.
- [x] **UI и локализация**: форма SFTP (тип, авторизация «Пароль SSH»/«Приватный
      ключ SSH», многострочный PEM, парольная фраза, отпечаток сервера с
      подсказкой, скрытие HTTP-переключателя, подсказки о сохранённых секретах),
      описание карточки `SFTP · Ключ SSH · user@host:port/папка`, обновлённая
      панель; переводы en/de/es для подписей, подсказок, валидации и ошибок;
      `dart tool/l10n_scan.dart` — 0 замечаний.
- [x] **Тесты**: `test/backup_sftp_test.dart` (fake-session: fingerprint/ключи/
      секреты, probe/файл/MITM/ретраи, таблица маппинга всех видов ошибок,
      redaction, list/upload temp+rename+cleanup, download-лимиты/symlink,
      delete, dispose, фабрика по умолчанию, быстрые ошибки реальной сессии и
      разбор PEM), сервисные тесты SFTP (CRUD/секреты/слияние/очередь),
      UI-тест формы и панели, `test/sftp_l10n_test.dart`, `test/ci_v38_test.dart`;
      `test/sftp_integration_test.dart` — реальный OpenSSH-сервер.
- [x] **CI**: job `sftp-integration` (ubuntu-latest) поднимает OpenSSH `sshd` с
      `internal-sftp` на `127.0.0.1:2222`, генерирует host key и два client-ключа
      (зашифрованный и обычный), прокидывает `LAN_SYNC_SFTP_IT*` и запускает
      `test/sftp_integration_test.dart`: неверный отпечаток отклоняется, верный
      принимается (ключ с фразой), неверная фраза/пароль дают понятные ошибки,
      полный цикл probe→upload→list→download→delete выполняется.
- [x] **Аудит и негативные сценарии**: path traversal/занятая файлом папка,
      симлинк при скачивании/листинге, превышение лимита, сбой rename и очистки
      временного файла, неверный PEM/фраза/пароль, отсутствие секретов в KV и
      сообщениях; `dart tool/dependency_audit.dart` — OK (195 пакетов).
- [x] **Проверки v3.8.0**: `flutter analyze --no-pub` — 0 issues;
      `dart tool/l10n_scan.dart` — 1244 статических строки, 173 динамических
      шаблона, 337 полей/шаблонов (0 замечаний); полный локальный прогон (без
      MSVC, SQLCipher-hooks временно отключены) — **712 passed, 4 skipped (SQLCipher + 3 SFTP IT), 0 failed**; покрытие:
      **67.4% исходного кода без `*.g.dart` (29773/44164), 78.1% бизнес-логика (19037/24361), сырой lcov 62.6% (32027/51153)**; гейт `--min 75 --min-overall 63` пройден; версия
      `3.8.0+29`.
- [x] **Ограничения v3.8.0**: Windows Authenticode-подписи EXE/установщика/MSIX
      не выполняются без `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` (в CI —
      dry-run self-signed); backpressure-провайдер `SecureConnection` в
      production не подключён (у `web_socket_channel`/`dart:io WebSocket` нет
      `bufferedAmount`); SFTP host key вводится вручную (без импорта
      `known_hosts`/TOFU), парольная авторизация SFTP в CI-IT не проверяется;
      ручной E2E на физических устройствах недоступен в среде агента.

## Доведение v3.7.0 (26.12.2026): безопасность, стабильность и продуктовые фичи

- [x] **Vault Import 2.0**: keyfile KeePass XML v1/v2/raw/hex/hashed, KDBX 3.1/4.x,
      пароль+keyfile и keyfile-only; изоляция расшифровки и bounded-распаковка
      `.1pux`/`.kdbx`; предпросмотр без паролей, дедупликация и политики
      `skipExisting/replaceExisting/addAnyway`, отчёт импорта, сохранение истории
      паролей; фикстуры и тесты `test/vault_import_v2_test.dart`.
- [x] **Share Links 2.0**: пароль (Argon2id/PBKDF2), unlock-страница с
      одноразовым nonce, сессии в памяти/cookie `lansync_share`, rate-limit и
      блокировка, журнал доступов, причины отзыва, fail-closed при повреждённом
      пароле, Range/continuation с учётом лимита и парольной сессии,
      `pruneShareLinks()` + остановка сервера, UI/веб-кабинет, предупреждение HTTP;
      security-ревью и регрессионные тесты.
- [x] **Relay 2.0**: `RelayConfig` env/CLI, TTL комнат, per-IP/общие лимиты,
      `/readyz`, graceful shutdown, backpressure, частичные кадры, метрики,
      исправления OOM/крашей и RFC6455-неточностей, Docker на совместимом runtime;
      33 standalone-теста.
- [x] **Sync Resilience**: отмена во время паузы, idle-таймаут и abort при ошибке
      передачи, отменяемая отдача `file_pull`, watchdog передач/цикла, новые поля
      snapshot, health-пункт `sync_engine`; тесты `test/sync_resilience_test.dart`.
      Backpressure-провайдер `SecureConnection` опциональный и в production не
      подключён: `dart:io WebSocket`/`web_socket_channel` не отдают
      `bufferedAmount`; защита — watchdog, таймауты и лимиты.
- [x] **Rules Engine webhook**: HTTPS allowlist origin, SSRF/DNS-rebinding защита
      с пиннингом IP, запрет редиректов/прокси/приватных IPv6, лимиты/таймауты,
      sanitized-история, dry-run без сети/DNS, UI редактора и allowlist; ревью и
      регрессионные тесты.
- [x] **Chat 2.1**: Drift schema v10 (`is_pinned/pinned_at`, `chat_thread_pins`),
      keyset-пагинация, SQL-поиск с фильтрами, пины сообщений/чатов, галерея,
      шифрованный экспорт `.lsyncchat` и полный текстовый экспорт; UI и тесты
      `test/chat_search_export_test.dart`, `test/ui_chat_v2_test.dart`.
- [x] **Бэкап 3-2-1 2.0**: WebDAV и S3-совместимые цели (SigV4), шифрование до
      отправки, `sha256` конверта, очередь с backoff, проверка/восстановление,
      SecretStore, UI, `docs/BACKUP.md`; тесты `test/backup_*_test.dart`.
      SFTP не входит (требует нового SSH-пакета и отдельного security-ревью).
- [x] **Remote Browser 2.1**: пагинация/сортировка, мультивыбор и пакетные
      операции, загрузка в папку, операции с папками, выбор конфликта скачивания,
      live-поиск, офлайн-очередь с `remoteQueueAuto`/backoff/повтором; UI и тесты
      `test/remote_browser_v2_test.dart`.
- [x] **LAN Clipboard 2.0**: rich-буфер (изображения/файлы) на Android и Windows,
      E2EE RPC с SHA-256 и лимитами, opt-in приёма/автоотправки, автоочистка,
      история и UI-вкладки; тесты `test/clipboard_rich_test.dart`,
      `test/ui_clipboard_v2_test.dart`.
- [x] **CI/релиз**: `tool/verify_release.dart` + шаг проверки релиза, Android
      emulator smoke API 36, Windows installer smoke, dry-run Authenticode,
      гейт покрытия `--min 75 --min-overall 63`; версия `3.7.0+28`,
      документация и переводы обновлены.
- [x] **Покрытие и тесты v3.7.0**: локальный полный прогон (без MSVC,
      SQLCipher-hooks временно отключены) — **686 passed, 1 skipped, 0 failed**;
      покрытие **67.4%** исходный код без `*.g.dart` (29423/43657), **78.4%**
      бизнес-логика (18771/23940), сырой lcov 62.5% (31677/50646); гейт
      `--min 75 --min-overall 63` пройден.
- [x] **Локализация**: `l10n_scan` — 1236 статических строк, 173 динамических
      шаблона и 335 полей/шаблонов, 0 замечаний; EN/DE/ES на паритете, тесты
      `test/l10n_test.dart`/`test/l10n_scan_test.dart`.
- [x] **Ограничения v3.7.0**: SFTP-цели бэкапа вне объёма; Windows
      Authenticode-подписи EXE/установщика/MSIX не выполняются без секретов
      сертификата (`WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD`), в CI —
      dry-run self-signed; backpressure-провайдер `SecureConnection` в
      production не подключён (см. Sync Resilience).

## Доведение v3.6.0 (26.12.2026)

- [x] **Vault: прямой локальный импорт `.1pux` и `.kdbx`** (v3.6.0):
      `lib/vault/passwords/vault_external_import.dart` — 1Password 8
      `export.data` (overview/details, TOTP, плоские `fields/urls`) и KeePass
      KDBX 3.1/4.x (AES-KDF, Argon2d/Argon2id, AES-256-CBC/ChaCha20, gzip,
      Salsa20/ChaCha20 для защищённых полей, HMAC/SHA-256 заголовка и блоков,
      лимиты 50 МиБ/20 000 записей, явные ошибки для Twofish/keyfile);
      UI-кнопки «Импорт 1Password .1pux»/«Импорт KeePass .kdbx», диалог пароля
      без сохранения; тесты `test/vault_external_import_test.dart` (фикстуры
      реального KDBX4 и 1PUX, неверный пароль, повреждение, сервис).
- [x] **Динамическая локализация**: `l10n_scan.dart` проверяет 998 статических
      строк и 154 интерполированных шаблона `Text`/`context.tr` на en/de/es;
      закрыты все динамические сообщения (ошибки, статусы, единицы,
      множественные формы), добавлены шаблоны de/es и тесты плюрализации;
      DE/ES-словари на паритете с EN.
- [x] **Relay**: устранена утечка `activeConnections`/комнат при массовом
      закрытии (подписка создаётся сразу, закрытие по `onDone`/`onError`,
      партнёр закрывается до отмены подписки); нагрузочный тест 12×4, тесты
      `maxRooms`/503 и обрыва ожидающего сокета; `docs/RELAY.md` обновлён.
- [x] **Vault-шаблоны и правила**: шаблоны защищённых заметок (Wi-Fi,
      банковская карта, документы, сервер, восстановление) в UI; 5 новых
      шаблонов Rules Engine (ночная синхронизация, смена сети, очистка после
      синхронизации, событие чата → буфер/уведомление).
- [x] **UI-вёрстка**: исправлены реальные overflow на узком экране
      (уведомления/автозаполнение — кнопки вынесены под текст, конфликтная
      политика — `isExpanded`+ellipsis), гонка таймера QR-приглашения при
      dispose; UI-тесты `test/ui_coverage_v36_test.dart`,
      `test/ui_sections_v36_test.dart`.
- [x] **CI и релиз**: retry-цикл Gradle-сборки Android (build.yml/release.yml
      против HTTP 429 Maven Central), проверка в `test/ci_v36_test.dart`;
      `docs/WINDOWS_SIGNING.md` с полной инструкцией Authenticode/MSIX
      (секреты в репозитории не заданы — ограничение зафиксировано);
      версия `3.6.0+27`.
- [x] **Покрытие тестами**: гейт ≥60% по исходному коду без сгенерированных
      `*.g.dart` и по бизнес-логике пройден — **60.9%** (21180/34781) и
      **74.1%** (13870/18708); сырой lcov включая `app_database.g.dart` —
      56.2% (23366/41559); 451 тест в наборе (локально в обходном режиме:
      450 passed, 1 skip SQLCipher; в CI с SQLCipher — полный прогон).
- [x] **Ограничение среды (не код)**: физические устройства и Windows-сертификат
      недоступны агенту — ручной E2E Wi-Fi Direct/реальные звонки/уведомления и
      подпись Authenticode требуют оборудования/сертификата; инфраструктура
      готова, ограничение зафиксировано в `docs/E2E_CHECKLIST.md` и
      `docs/WINDOWS_SIGNING.md`.

## P0 — Надёжность, безопасность, сопряжение и установщик Windows

- [x] **Сопряжение Windows↔Android после QR** (v3.4.0): исправлена потеря
      `pair_ok` при закрытии `/pair`, упорядочено закрытие канала, loopback-тесты
      `test/pairing_flow_v34_test.dart` (QR, 6-значный код, повторное сопряжение,
      неверный код, просроченный QR).
- [x] **Установщик Windows** (v3.4.0, v3.5.0): `StopRunningApp` в Inno Setup
      (`SetupLogging`, `UsePreviousAppDir`, `RestartApplications=no`), проверка
      Authenticode для `lan_sync.exe`/установщика и `signtool verify` для MSIX в
      `release.yml`, инструкция по SmartScreen/MOTW и подписи. Секреты
      `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD` в репозитории не заданы —
      инфраструктура готова, артефакты без сертификата собираются неподписанными
      с явным статусом в CI.
- [x] **Гонка auto-release** (v3.4.0): `auto-release.yml` проверяет совпадение
      `head_sha` с актуальным `origin/main` и отсутствие более нового активного
      запуска `Build Android & Windows`.
- [x] **Стабилизация CI** (v3.4.0–v3.5.0): устранены тайминговые гонки,
      тесты ждут события/историю; релизные прогоны v3.4.0, v3.4.1 и v3.5.0
      зелёные по всем трём платформам.
- [x] **Обновления** (v3.4.0, v3.5.0): кэш последнего удачного зеркала в KV,
      приоритет быстрых зеркал, пользовательское HTTPS-зеркало в настройках и
      бэкапе настроек, `keyId`/таблица ключей и ротация Ed25519 в
      `docs/UPDATES.md`, verify-шаг подписи манифеста в `release.yml`.
- [x] **CI/зависимости** (v3.4.0, v3.5.0): Actions обновлены до
      Node 24-совместимых версий, добавлен Dependabot (pub/Actions/Gradle),
      `tool/dependency_audit.dart` и CycloneDX SBOM в CI; обновления Gradle
      (9.9.4), Kotlin (2.5.0), `androidx.core` (1.20.0) внесены вручную,
      Dependabot PR закрыты.

## P1 — Качество, тесты, локализация, UI и оформление APK

- [x] **Android APK: вертикальный текст/вёрстка** (v3.4.0, v3.5.0): hero-карточка
      и сетка быстрых действий адаптивны (320–412 dp, портрет/ландшафт, textScale
      1.3–2.0), исправлены 8 overflow-багов (Vault-баннер, журнал, скелетоны,
      проводник, надёжность, корзина, чип здоровья, диалоги устройств),
      widget-тесты узких экранов и диалогов; тёмная/светлая темы и акценты
      покрыты существующими expressive-тестами.
- [x] **Покрытие тестами ≥60%** (v3.5.0): гейт `tool/coverage_gate.dart`
      проверяет бизнес-логику без `lib/ui/` и `*.g.dart` — **74.1%** (порог 60%),
      общее покрытие 53.7% выводится отдельно; 427 локальных тестов (fuzz
      манифеста/подписи, зеркала, upgrade/rollback, relay, Vault CSV, dry-run
      правил, clipboard privacy, БД CRUD, сервисы, UI-сценарии и диалоги).
- [x] **E2E-чек-лист Windows+Android** (v3.5.0): `docs/E2E_CHECKLIST.md` с
      результатами автоматизации (loopback/эмулятор API 36/релиз v3.4.1) и
      явным перечнем ручных проверок, недоступных в среде агента.
- [x] **Локализация DE/ES до паритета с EN** (v3.5.0): словари заполнены до
      паритета (1744 EN / 1805 DE / 1804 ES exact; 524/532/532 dynamic),
      добавлены тесты паритета, отсутствия кириллицы/дублей, динамические
      шаблоны сообщений об ошибках, единицы/длительности; CI-сканер
      `tool/l10n_scan.dart` проверяет все статические `Text`/`context.tr`
      (988 строк).
- [x] **UI/доступность** (v3.2.0–v3.5.0): expressive-стиль, контраст из
      `ColorScheme`, тач-таргеты ≥44–48 dp, адаптив 320 dp/планшет/десктоп,
      тёмная тема, `Semantics` для сложных плиток; исправлены overflow и утечки
      `TextEditingController` в диалогах Vault.

## P2 — Функциональное развитие

- [x] **Постоянная синхронизация буфера** (v3.4.0, v3.5.0): opt-in
      автоотправка, фильтр паролей/токенов/PIN до 4000 символов, пауза,
      TTL истории 24 ч, `clearHistory()`, маскирование секретов в журнале.
- [x] **Живые статусы сопряжённых устройств на дашборде** (v3.4.0):
      периодический `fetchRemoteStatus` (батарея/диск/online) и кэш.
- [x] **Центр передач 2.0** (v3.5.0): ETA, график скорости с пиком, история,
      фильтры, очередь активных передач и изменение лимита скорости на лету
      (Без лимита/1/2/5/10/25 МБ/с) с немедленным применением.
- [x] **Relay/внешний доступ** (v3.4.0, v3.5.0): `tool/relay_server.dart`
      (`/health`, `/metrics` Prometheus, валидация ID, лимит кадра 16 МиБ/close
      1009, лимит комнат 4096/HTTP 503), `deploy/relay/Dockerfile`, `docs/RELAY.md`
      (Docker + Caddy/nginx TLS), NAT traversal через `relay_tunnel_service.dart`,
      инструкции по доверенному TLS веб-кабинета.
- [x] **Vault/контакты** (v3.4.0, v3.5.0): импорт Bitwarden JSON и CSV
      Chrome/Edge/1Password/KeePass (BOM, OTPAuth, fallback по позициям;
      шифрованные `.kdbx/.1pux` предварительно экспортируются в CSV), шаблоны
      заметок, HIBP-отчёты и мониторинг.
- [x] **Автоматизация** (v3.5.0): шаблоны правил, dry-run с пошаговой
      проверкой без изменения истории, уведомление о сбое планового бэкапа
      (не чаще раза в сутки), `targetSdk 36`.

## P3 — Процесс

- [x] **Локальная проверка и документация** (v3.5.0): `tool/dev_check.ps1`,
      `docs/DEV_SETUP.md` (MSVC/SQLCipher и обходной путь локальных тестов),
      актуализированы README, `docs/THREAT_MODEL.md`, навык `lan-sync-release`.
- [x] **Последовательные релизы** (v3.4.0 → v3.4.1 → v3.5.0): работа
      разбита на релизы, каждый прошёл CI и опубликован с 8 ассетами и подписанным
      манифестом.

## Финальные критерии

- `dart format`, `flutter analyze --no-pub` — 0 issues, `dart tool/l10n_scan.dart`
  без замечаний, тесты зелёные, гейты покрытия (общее без `*.g.dart` ≥63% и
  бизнес-логика ≥75%) — выполнено в v3.8.0 (67.4% и 78.1%; в v3.7.0 было 67.4% и 78.4%).
- Изменения в `origin/main`, авто-релиз v3.8.0 создан, 8 ассетов, подписанный
  манифест, проверены зеркала и Windows-установщик (v3.7.0 — аналогично).
- `git status --short` пуст; отчёт по каждому пункту, проверкам и ограничениям.

---

# План дальнейшего развития LAN Sync (v3.9.0 → v4.x, «топ-уровень»)

Составлен 27.12.2026 по фактическому состоянию v3.8.0. Принципы: без облачных
серверов и телеметрии по умолчанию, E2EE и path-safety не ослабляются, каждая
фича доводится до UI + тестов + зелёного CI + релиза. Приоритеты: **P0** —
безопасность/надёжность/блокеры релиза, **P1** — качество и ключевой UX,
**P2** — новые продуктовые возможности, **P3** — процесс и масштабирование.

## 1. Доедлки и известные ограничения (P0–P1)

| №   | Пункт                                                                                                                                                                                                                                                            | Приоритет | Этап                            | Зависимости / риски                                                                          | Критерии готовности                                                                                                                                                                           |
| --- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------- | ------------------------------- | -------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| 1.1 | **Backpressure потока чанков `SecureConnection`**: протокольное окно подтверждений (negotiated capability/версия handshake), получатель подтверждает обработанные байты после записи/распаковки, отправитель ждёт окно; обратная совместимость со старыми пирами | P0        | v3.9.0                          | изменение wire-протокола; тесты со старым пиром и loopback; нужны ack-метрики                | окно ≤ 16 МиБ в полёте, нет роста памяти при медленном получателе, старый пир работает без окна, loopback-тесты + нагрузочный тест медленного получателя, метрики `flowControlPaused/Resumed` |
| 1.2 | **Реальные подписи Windows**: EXE, установщик Inno, MSIX через `signtool`/`signtool verify` при наличии `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD`; обновление документации и релизного чек-листа                                                         | P0        | v3.9.0 (при получении секретов) | внешний блокер: сертификат Code Signing + timestamp URL; SmartScreen репутация не мгновенная | подписанные артефакты в релизе, `Get-AuthenticodeSignature` = Valid, MSIX `signtool verify /pa /fd SHA256`, обновлённый `docs/WINDOWS_SIGNING.md`, dry-run остаётся для PR                    |
| 1.3 | **SFTP: импорт `known_hosts` и управление отпечатками**: разбор `~/.ssh/known_hosts` (plain/hashed hostnames), импорт `SHA256:...` и публичного ключа, ротация отпечатка с подтверждением, отображение типа ключа                                                | P1        | v3.9.0                          | парсинг hashed known_hosts (HMAC-SHA1), UI подтверждения; не вводить TOFU по умолчанию       | unit-тесты plain/hashed/несколько ключей/конфликт, UI-импорт, при смене ключа явное подтверждение, отпечаток по-прежнему обязателен                                                           |
| 1.4 | **SFTP: парольная авторизация в CI-IT и jump host**: второй OpenSSH-пользователь с паролем (или `AuthorizedKeysCommand`) и опциональный ProxyJump/через relay                                                                                                    | P1        | v3.9.0                          | настройка sshd в CI, секрет пароля только в тесте; ProxyJump — later                         | CI-IT покрывает пароль SSH и отказ неверного пароля; `probe/upload/download` через jump host (если включено), таймауты и redaction                                                            |
| 1.5 | **SFTP: потоковая загрузка/скачивание больших копий** без полной буферизации в RAM (сейчас лимит 512 МиБ и память целиком), докачка `.part` и проверка SHA-256                                                                                                   | P1        | v3.10.0                         | интерфейс адаптера `Stream`/`IOSink`, согласование с `BackupService`                         | пик RAM на 512 МиБ файле ≤ 32 МиБ, обрыв сети возобновляется с Range/смещения, SHA-256 проверяется до rename                                                                                  |
| 1.6 | **Физический E2E**: Android↔Windows на реальных устройствах (QR/код, Wi-Fi Direct, файлы, фото, чат, звонки, уведомления, Clipboard 2.0, Vault/passkeys, SFTP/WebDAV/S3-бэкап и восстановление, обновление поверх)                                               | P0/P1     | каждый релиз                    | внешний блокер: устройства и чистые профили; чек-лист `docs/E2E_CHECKLIST.md`                | заполненный чек-лист с датой/сборкой/устройствами, скриншоты/логи без секретов, найденные дефекты закрыты или оформлены                                                                       |
| 1.7 | **Android background и OEM-агрессивные прошивки**: возобновляемая передача после убийства процесса/сна, foreground service, WorkManager для бэкапов/чата, диагностика ограничений батареи                                                                        | P1        | v3.9.x–v3.10.0                  | ограничения Android 14–16, OEM (Xiaomi/Huawei/Samsung); Android-манифест и разрешения        | передача продолжается после повторного запуска, тесты на эмуляторе API 36, инструкции в UI для автозапуска/battery exemption                                                                  |
| 1.8 | **Windows: подпись/защита обновлений без сертификата**: проверка неподписанных обновлений только по HTTPS+SHA-256+подписи манифеста Ed25519, предупреждение пользователю, откат при несоответствии                                                               | P0        | v3.9.0                          | политика безопасности, UX-предупреждение                                                     | тесты tamper/подмены/отсутствия подписи, откат версии, документация модели угроз                                                                                                              |

## 2. Надёжность и безопасность (P0–P1)

1. **Протокол и транспорт (v3.9.0):** capability negotiation в handshake,
   версионирование кадров, ack-окно (1.1), heartbeat/keepalive для relay и
   прямых соединений, ограничение очереди RPC и отмена «зависших» запросов по
   таймауту; fuzz-тесты JSON/бинарных кадров, покрытие всех веток декодера.
2. **Резервное копирование (v3.9.0–v3.10.0):** инкрементальные/дельта-бэкапы
   (сейчас полный снимок БД): отдельные шифрованные конверты и манифест,
   проверка целостности всей цепочки, тест восстановления на чистом профиле,
   ротация ключей шифрования бэкапа, экспорт/импорт настроек целей без секретов,
   лимит и очистка временных файлов, квоты и предупреждение о заполнении диска.
3. **Vault и passkeys (v3.9.x):** ревизия crypto (Argon2id параметры,
   PBKDF2 ≥ 100k, AES-GCM AAD, затирание временных копий), WebAuthn/CTAP
   совместимость с популярными сайтами, экспорт passkeys (только с
   подтверждением), аудит HIBP/утечек, ротация паролей, блокировка при
   неактивности, защита скриншотов на Android, тесты импорта `.1pux/.kdbx`
   на реальных больших файлах, fuzz парсеров.
4. **Правила и автоматизация (v3.10.0):** больше триггеров (зарядка/сеть/
   геозона без утечки координат, время), конструктор условий, dry-run
   покрытие всех действий, лимиты на число правил и частоту webhook,
   подпись/контроль версий правил, откат ошибочных изменений.
5. **Веб-доступ/Share Links/Relay (v3.9.x):** обязательный HTTPS для
   парольных ссылок (или явное предупреждение), CSP/HSTS/security headers,
   CSRF-токены, лимиты по IP/сессиям, аудит зависимостей, нагрузочные тесты
   relay (100+ комнат, медленные клиенты), graceful drain, метрики Prometheus,
   Docker healthcheck, ротация TTL, подпись relay-конфигов.
6. **Секреты и бинарники (v3.9.0):** ключи только в `SecretStore`,
   проверка отсутствия секретов в логах/бэкапах тестами и сканером; SBOM в
   релизе, автоматический `dependency_audit` и проверка уязвимостей (OSV) в
   CI, reproducible build metadata, подпись манифеста/ассетов, проверка
   сертификатов Android при обновлении (уже есть) + тесты MITM/подмены.

## 3. Внедрение новых фич (P2)

| Фича                                                               | Этап    | Описание и ценность                                                                                                                                                                                                                                                                  | Критерии готовности                                                                                                                                                                                                             |
| ------------------------------------------------------------------ | ------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Мультиустройство (3+ устройства), выбор получателя и сети (P1)** | v3.10.0 | сопряжение нескольких устройств с ролями и E2EE-ключами на устройство; при отправке — выбор «кому» (одно/несколько устройств), «что» (файлы/папки/буфер/ссылки/чат/фото) и «по какой сети» (авто/LAN/облако/Wi-Fi/mobile) с маршрутизацией, лимитами и отзывом                       | протокол и реестр устройств, миграция схемы, UI выбора получателей/сети, loopback-тесты на 3+ узла, ручной E2E с 3 устройствами, отзыв устройства                                                                               |
| **Облако по мобильной сети в одно нажатие (P1)**                   | v3.10.0 | синхронизация вне локальной сети через облачный E2EE-relay: одно нажатие/тумблер «Облако» включает облако, приложение автоматически находит сопряжённые устройства и поднимает шифрованный туннель через мобильную сеть (авто-переключение LAN→облако, без ручной настройки сервера) | one-tap включение и авто-подключение, relay не видит открытый текст, переключение Wi-Fi↔LTE без потери сессии/докачки, лимиты/квитанции трафика и согласие на мобильные данные, E2E-тесты relay/TURN, docs и тумблер отключения |
| **Видеозвонок (P2)**                                               | v3.11.0 | E2EE видеозвонок 1:1 (расширяемо на группу) по WebRTC с signaling через `SecureConnection`, LAN и TURN/облако, управление камерой/микрофоном, входящий вызов, переключение сетей, историей звонков                                                                                   | физический E2E Windows↔Android + мобильная сеть через TURN, шифрование медиа, permissions/foreground, отмена/завершение/очистка ресурсов, audio/video тесты                                                                     |
| **Инкрементальный бэкап и версии**                                 | v3.10.0 | цепочка полный+инкременты, восстановление на точку во времени, ретенция версий, проверка целостности цепочки                                                                                                                                                                         | тесты восстановления любой точки, откат цепочки, совместимость со старыми полными копиями                                                                                                                                       |
| **Умный поиск и командная палитра**                                | v3.9.x  | глобальный поиск по файлам/чату/Vault/правилам с горячей клавишей на ПК, фильтры, нечёткий поиск, локализация                                                                                                                                                                        | UI-тесты, доступность с клавиатуры, производительность на 10k записей                                                                                                                                                           |
| **Медиа-галерея и предпросмотр**                                   | v3.10.0 | единая лента фото/видео/голосовых, миниатюры, EXIF-безопасность, офлайн-кэш, очистка                                                                                                                                                                                                 | лимиты памяти/диска, тесты на больших файлах, Android/Windows                                                                                                                                                                   |
| **Улучшенный автозаполнитель Vault**                               | v3.10.0 | расширение браузера: WebAuthn/passkeys, TOTP, поля карт/адресов, защита от фишинга (origin binding), UX онбординга                                                                                                                                                                   | E2E-тесты расширения, CSP/безопасность, ревью манифеста                                                                                                                                                                         |
| **Чат 3.0**                                                        | v3.11.0 | ветки/цитаты, редактирование/удаление с историей, голосовые с волной, видеосообщения, поиск по вложениям, шифрованные групповые ключи                                                                                                                                                | миграция Drift, E2EE-тесты, UI/UX-ревью, лимиты вложений                                                                                                                                                                        |
| **Локальная диагностика и экспорт логов**                          | v3.9.x  | центр «Здоровье», redaction перед экспортом, понятные коды ошибок, инструкции по исправлению                                                                                                                                                                                         | тесты redaction, экспорт без секретов, локализация                                                                                                                                                                              |
| **Настройки и онбординг 2.0**                                      | v3.9.x  | мастер первого запуска (язык, тема, папки, сопряжение, бэкап), подсказки, адаптив 320dp–4K, доступность WCAG AA                                                                                                                                                                      | widget-тесты размеров/тем/масштаба текста, a11y-аудит, золотые тесты                                                                                                                                                            |
| **Темы/иконки/бренд**                                              | v3.9.x  | expressive Material 3, динамические акценты, альтернативные иконки, плавные переходы                                                                                                                                                                                                 | визуальный аудит, контраст, golden-тесты, отсутствие overflow                                                                                                                                                                   |

### 3.1. Детализация: мультиустройство и выбор сети, облако по мобильной сети, видеозвонок

1. **Сопряжение нескольких устройств и адресная передача (P1, v3.10.0).**
   - Реестр сопряжённых устройств (3+): устройство-владелец, доверенные
     устройства, группы/метки, отдельные E2EE-ключи и nonce-состояние на каждый
     пин, отзыв/пересопряжение без влияния на остальные пиры; presence и
     активный путь связи (LAN/облако/офлайн) на дашборде.
   - UI «Отправить»: выбор получателя (одно или несколько устройств), типа
     данных (файлы/папки, буфер обмена, текст/ссылки, чат, фото-бэкап,
     контакт/Vault-элемент) и сети: `Авто` (LAN предпочтительно, облако при
     отсутствии LAN), `Только LAN`, `Только облако`, `Wi-Fi only`,
     `Мобильная сеть разрешена`; политика по умолчанию задаётся на устройство
     и может переопределяться для конкретной передачи.
   - Маршрутизатор передачи: проверка доступности пира по LAN → при
     необходимости облако, параллельная отправка на несколько получателей с
     независимыми очередями/лимитами/повторами, отображение фактического
     маршрута и причины выбора, ручные лимиты скорости на устройство, пауза и
     отмена.
   - Критерии готовности: loopback-тесты на 3+ узла (LAN-only, cloud-only,
     fallback, offline-очередь, отзыв), матрица «кому × что × сеть», UI-тесты
     выбора, ручной E2E с тремя устройствами, журнал без секретов.

2. **Облако по мобильной сети в одно нажатие (P1, v3.10.0).**
   - Одно нажатие: крупный тумблер «Облако» на дашборде/быстрых действиях и
     в настройках — после первого явного согласия включает облачный режим;
     приложение само находит сопряжённые устройства, поднимает шифрованный
     туннель через `wss`/TURN и автоматически переключается с LAN на облако
     при уходе из домашней сети и обратно без ручной настройки сервера.
   - Транспорт и безопасность: существующий E2EE-слой (`X25519` + `Ed25519`
     - `AES-256-GCM`) поверх облачного relay; relay/TURN видит только
       шифрованные кадры и минимальные метаданные (deviceId комнаты/маршрута,
       объём, время), не имеет ключей и не может расшифровать трафик; токены
       устройств/комнат подписываются Ed25519, короткоживущие, отзываемые;
       защита от перебора/абьюза, лимиты и квоты, kill switch и журнал
       подключений без секретов.
   - Сеть и стоимость: явное согласие на мобильные данные (первый запуск),
     настройки `Wi-Fi only` / `Мобильные данные разрешены` / `Роуминг
запрещён`, предупреждение о трафике, пауза фоновых передач при экономии
     заряда, докачка после обрыва/смены сети, keepalive и автопереподключение.
   - Критерии готовности: one-tap включение и авто-подключение к пиру менее
     чем за 5 с в тестовом окружении; relay не может расшифровать кадры
     (негативный тест); переключение Wi-Fi↔LTE с продолжением передачи и
     проверкой SHA-256; лимиты/таймауты/квитанции; интеграционный стенд
     relay+TURN, документация приватности и стоимости, тумблер полного
     отключения облака.
   - Зависимости и риски: развёртывание и сопровождение relay/TURN-серверов,
     домен и TLS, NAT/CGNAT мобильных операторов, стоимость трафика и
     ёмкость, ограничения фоновой работы Android, согласие пользователя на
     облако (без скрытой передачи данных).

3. **Видеозвонок (P2, v3.11.0).**
   - 1:1 E2EE видеозвонок между сопряжёнными устройствами через WebRTC
     (DTLS-SRTP; signaling `call_invite/accept/reject/ice/end` по
     `SecureConnection`), ICE host/STUN/TURN: в LAN — прямое соединение, в
     мобильной сети — через TURN/облачный relay; в перспективе групповой
     звонок и демонстрация экрана.
   - UX: входящий/исходящий вызов, принятие/отклонение, mute микрофона,
     вкл/выкл камеры, переключение фронтальной/основной камеры,
     динамик/наушник, PiP/сворачивание, таймер и история звонков, понятные
     ошибки сети, foreground service и уведомление на Android, разрешения
     камеры/микрофона с объяснением.
   - Критерии готовности: физический E2E Windows↔Android (LAN и мобильная
     сеть через TURN), проверка шифрования медиа, работа после смены сети,
     отсутствие утечек камеры/микрофона после завершения, обработка отказа в
     разрешениях, тесты signaling/состояний на fake-медиа и loopback, ревью
     разрешений и манифеста.
   - Зависимости и риски: нативный WebRTC-стек (`flutter_webrtc` или
     аналог), сборка Android/Windows с новыми нативными библиотеками,
     ограничения Android 14+ на камеру в фоне, расход батареи/тепла, TURN-
     трафик и его стоимость, обязательный ручной E2E на реальных камерах.

## 4. Качество, тесты, производительность (P1–P2)

- **Покрытие:** цель v3.9.0 — ≥70% исходного кода без `*.g.dart` и ≥80%
  бизнес-логики; v4.0.0 — ≥75%/85%. Добавить тесты на реальную
  `DartSshSftpSession` (inject-транспорт/loopback SSH-сервер в тестах), все
  ветки error-mapping, `_waitForSendBuffer`/ack-окно, миграции Drift с
  фикстурами старых БД, восстановление после сбоев.
- **Fuzz/property:** кадры WebSocket/E2EE, JSON handshake, relay RFC6455,
  парсеры known_hosts/Vault/CSV/KDBX/1PUX, пути `PathSanitizer`, лимиты
  размеров; детерминированные seed и регрессионные корпуса.
- **Производительность:** бенчмарки синхронизации 10k файлов, памяти при
  передаче 1–4 ГБ, UI-профилирование (jank), время запуска Windows/Android,
  размер APK/EXE; бюджеты в CI (мягкие пороги + отчёт).
- **Локализация:** паритет ru/en/de/es, вычитка носителями, новые языки (fr,
  pt-BR, pl) через словари; `l10n_scan` в CI; проверка плюрализации и валют.
- **Доступность:** Semantics/ExcludeSemantics для сложных плиток, фокус-
  навигация на Windows, контраст AA/AAA, масштаб текста 2.0 на 320dp.

## 5. Процесс, CI/CD и релизы (P3)

1. **Ветки/релизы:** trunk-based `main`, мелкие осмысленные коммиты,
   Conventional Commits, авто-релиз по зелёному `Build Android & Windows` и
   тегу `vX.Y.Z`, 8 ассетов, подписанный манифест, проверка `verify_release`.
2. **CI-матрица:** Windows (analyze+tests, MSVC+SQLCipher, сборка), Ubuntu
   (APK, эмулятор API 36, OpenSSH SFTP IT), Windows x64 (installer smoke,
   dry-run Authenticode), периодический ночной прогон нагрузочных/долгих
   тестов, кэш Flutter/pub/Gradle, таймауты и ретраи только для сети.
3. **Безопасность цепочки поставок:** Dependabot (pub/Actions/Gradle),
   `dependency_audit`, OSV/SCA, SBOM CycloneDX, фиксация версий Actions по
   SHA, минимальные permissions, секреты только в GitHub Secrets, ревью
   релизных PR, план ротации ключей (Android, Ed25519 манифеста, Windows).
4. **Документация:** `README` (что нового/стек), `docs/PLAN.md` (этот план),
   `docs/THREAT_MODEL.md`, `docs/BACKUP.md`, `docs/E2E_CHECKLIST.md`,
   `docs/WINDOWS_SIGNING.md`, `docs/UPDATES.md`, `docs/RELAY.md`,
   `docs/DEV_SETUP.md`, навыки и команды OpenCode; ADR на ключевые решения.
5. **Поддержка:** шаблоны issue/PR, руководство по диагностике, политика
   безопасности (SECURITY.md), канал обратной связи без телеметрии.

## 6. Этапы и критерии выхода

| Релиз       | Содержание                                                                                                                                                                                    | Критерии готовности (DoD)                                                                                                                                                                                       |
| ----------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **v3.9.0**  | Backpressure-окно v2 (1.1), SFTP known_hosts/ротация/парольный IT (1.3–1.4), защита неподписанных обновлений (1.8), диагностика/онбординг, рост покрытия                                      | analyze 0, l10n 0, покрытие ≥70/80, зелёный CI со всеми job'ами (включая `sftp-integration`), 8 ассетов, подписанный манифест, обновлённые docs, ручной E2E-чек-лист (или явно зафиксированные внешние блокеры) |
| **v3.9.x**  | Патчи надёжности, OEM-батарея, Share/Relay hardening, UX-полировка; подготовка реестра устройств и облачного relay/TURN                                                                       | нет P0/P1-дефектов, регрессионные тесты, зелёный CI, обратная совместимость протокола/БД                                                                                                                        |
| **v3.10.0** | Потоковый SFTP и инкрементальные бэкапы (1.5, 2.2), сопряжение 3+ устройств и выбор «кому/что/по какой сети», облако по мобильной сети в одно нажатие (3.1), галерея/правила, автозаполнитель | миграции Drift с тестами, E2EE-ревью, loopback-тесты 3+ узлов и relay/TURN, нагрузочные тесты, обновлённая модель угроз, ручной E2E на 3 устройствах и мобильной сети, зелёный CI и релиз                       |
| **v3.11.0** | Видеозвонок 1:1 (WebRTC/TURN, 3.1), Chat 3.0, групповые ключи                                                                                                                                 | физический E2E Windows↔Android (LAN + TURN), E2EE-ревью медиа, разрешения/foreground, зелёный CI и релиз                                                                                                        |
| **v4.0.0**  | Крупный UX/платформенный релиз (новый онбординг, палитра/поиск, темы, групповые видеозвонки, выбранные P2), Windows-подписи при наличии сертификата                                           | все P0 закрыты или имеют принятый риск-план, покрытие ≥75/85, физический E2E на Windows+Android (LAN, мобильная сеть/облако, видеозвонок), миграция без потерь, документация и `verify_release`                 |

## 7. Риски и зависимости

- **Внешние блокеры:** Windows Code Signing сертификат и timestamp-сервис;
  физические Android/Windows-устройства и чистые профили (в т.ч. 3+ устройства,
  камеры/микрофоны для видеозвонка); доступ к реальному SSH/SFTP-серверу
  заказчика; облачный relay/TURN-хостинг, домен и TLS-сертификаты, стоимость
  трафика мобильных операторов; магазины расширений/браузеры; сетевые лимиты
  GitHub/Maven Central.
- **Технические риски:** изменение wire-протокола (backpressure/мультиустройство/
  облако) может сломать старых пиров — обязательны capability negotiation и
  тесты смешанных версий; NAT/CGNAT и смена сетей Wi-Fi↔LTE; ограничения
  фоновой работы Android 14–16 и доступа к камере; расход батареи/тепла и
  стоимости мобильного трафика; нативный WebRTC-стек и сборка Android/Windows;
  SQLCipher/native assets на новых Flutter/Dart; рост APK/памяти; утечки
  секретов/метаданных через логи, ошибки или облачный relay — закрывать
  E2EE-контуром, redaction и тестами.
- **Организационные:** рост сложности тестов и времени CI (баланс: threads
  pool, кэш, разделение job'ов); необходимость ручного E2E при каждом
  крупном релизе (LAN, мобильная сеть/облако, видеозвонок, SFTP); поддержка
  нескольких языков и документации; явное согласие пользователя на облако и
  мобильные данные, политика конфиденциальности метаданных relay.
- **Меры:** поэтапные релизы с обратимыми миграциями, feature flags для
  протокольных изменений, явные тумблеры облака/мобильных данных с
  предупреждением о трафике, обязательные security/UX-ревью, автоматические
  гейты (analyze, l10n, dependency_audit, coverage, release verify), честная
  фиксация ограничений в docs и итоговом отчёте.
