# ADR-002: нативное ядро LAN Sync v2.0 на Rust

- Статус: принято (этапы 0–8, чистая логика и криптография)
- Дата: 30.12.2026
- Область: LAN Sync v2.0 (`rust/`, `docs/`, план `docs/PLAN.md` раздел
  «LAN Sync v2.0»), базовая точка — v4.0.0 / Drift schema v11
- Связанные документы: `docs/PLAN.md`, `docs/THREAT_MODEL.md`,
  `docs/ADR-001-multidevice-cloud-call.md`, `docs/DONORS.md`

## 1. Контекст

План v2.0 требует личное облако («мини-Immich»), автономное управление
питанием ПК, Offline-First кэш Android, E2EE Telegram-мост, локальный
компьютерный интеллект, гибридный AI-оркестратор с Privacy Gate, голосового
агента и 7 модулей «Экосистемы ПРО». Жёсткие ограничения:

- никаких Python, Node.js/Electron, Docker, WSL2 в продукте, сборке моделей и
  фоновых службах — только Rust/C/C++/Kotlin/Flutter;
- Zero-Knowledge E2EE, секреты не логируются и не попадают в KV;
- аддитивность: существующие протоколы LAN Sync v4.0 (SHA-256, E2EE
  `SecureConnection`, `PathSanitizer`, relay, бэкапы) не ломаются;
- целевые платформы: Windows 10/11 x64 (GPU 6 ГБ VRAM, 32 ГБ RAM, NVMe) и
  Android ARM64 API 28–35.

В рамках этой итерации создан самостоятельный Rust 2021 workspace `rust/` из
9 крейтов. Он содержит детерминированную логику, криптографию и контракты,
покрытые модульными тестами, и **не тянет** тяжёлые сетевые/GPU-зависимости
(`grammers`, `ort`, `axum`, `quinn`, `iroh`, `windows-sys`), чтобы сборка и
`cargo test`/`cargo clippy` проходили на Windows и Linux без целевого
оборудования.

## 2. Решение: границы модулей Rust/Flutter

```
Flutter UI (Material 3, lib/ui, lib/l10n)
   │  flutter_rust_bridge v2 + cargokit (следующий слой; здесь не добавлялись)
   ▼
OmniCore SDK контракт (ModuleManifest: module_id="lansync", crypto_namespace="lansync",
   topics #inbox_media/#index_sync/#on_demand/#control/#ai_chat,
   privacy_default STRICT_LOCAL для «Документы/Личное/Семья», SANITIZED_CLOUD для фото,
   ai_slot_request P2_BACKGROUND)
   ▼
rust/
 ├─ lansync_core      BLAKE3 · FastCDC · zstd-кадр LSZ1
 ├─ lansync_storage   int8/Packed2 · косинус · top-k · LSV1 · оценка кэша
 ├─ lansync_net       ingest-план .sync-tmp → rename · conflict-copy · resume · pinning · WoL · token bucket
 ├─ lansync_power     cron/interval/one-time · политики · guard'ы · профили
 ├─ lansync_tg        BIP-39 · HKDF · ChaCha20-Poly1305 LSTG · anti-replay · квоты · очередь
 ├─ lansync_vision    качество · dedupe серий · инкрементальный DBSCAN · NMS · производные
 ├─ lansync_ai        Privacy Gate · PII/EXIF · AiRouter/fallback · SSE · выбор локальной модели
 ├─ lansync_agent     Kill-Switch · опасные действия · Set-of-Mark · экранный Privacy Gate · PTT
 └─ lansync_pro       Screen Recall · Scribe · KVM · Clipboard · RPA · Trip Guard · Self-Updater
   ▼
Платформенные/сетевые адаптеры (следующий слой, требуют целевого оборудования):
   grammers+rustls · axum+quinn · iroh · mdns-sd · ort (DirectML/CUDA) · xcap · enigo ·
   uiautomation-rs · WASAPI/whisper.cpp/sherpa-onnx/Piper/openWakeWord · NVENC/MF ·
   arboard · rdev · sysinfo · notify · self_replace · Windows Session 0 service
```

Границы:

- **Flutter/Dart** отвечает за UI, Drift/SQLCipher, существующие сервисы v4.0
  (`SyncEngine`, Vault, чат, relay, бэкапы, правила), хранение секретов в
  `flutter_secure_storage`/Keystore и за оркестрацию вызовов Rust через
  `flutter_rust_bridge` v2.
- **Rust** отвечает за криптографию/хеши/чанкование/сжатие, планирование
  приёма, расписания питания, формат конвертов и anti-replay, метрики/кластеры,
  Privacy Gate/маршрутизацию AI (без сетевых вызовов), логику безопасности
  агента и модули ПРО. Все ключи передаются в Rust вызывающей стороной из
  защищённого хранилища; сами крейты ключи не персистят и не логируют.
- **Адаптеры** инкапсулируют реальные сокеты, GPU, Win32/Android API и ОС.
  Крейты предоставляют им чистые функции/трейты (`SelfReplacer`,
  `invoke`-замыкание в `AiRouter`, планы `IngestPlan`/`ResumePlan`, конверты
  `LSTG` и т. д.), что позволяет тестировать поведение без оборудования.
- **Запрещённые среды** не используются: в `rust/` нет скриптов на Python/Node,
  нет Dockerfile, нет вызовов внешних процессов.

### 2.1. Контракт OmniCore / Standalone

Крейты не зависят от OmniCore SDK. Контракт `ModuleManifest` (см. `PLAN.md`)
остаётся на уровне Flutter/Dart-пакета `packages/omnicore_sdk` (следующий
слой). Standalone-режим использует те же крейты напрямую:
`privacy_default = STRICT_LOCAL` для каталогов «Документы/Личное/Семья»
реализуется `PrivacyGate::standalone(root)`; `SANITIZED_CLOUD` для «Фото» —
белым списком с обязательной санитизацией; 5 топиков Telegram —
`lansync_tg::Topic::ALL` (`#inbox_media`, `#index_sync`, `#on_demand`,
`#control`, `#ai_chat`).

## 3. Миграция с v4.0.0 / schema v11 → v12

Текущая база — Drift schema v11 (`app_database.dart`), SQLCipher, ключ в
`SecretStore`. В этой задаче файлы `lib/core/database/app_database.dart`,
`pubspec.*`, `lib/ui/providers.dart`, `lib/main.dart` **не редактировались**
(запрет рамок задачи); миграция описана как контракт для следующего шага и
опирается на уже подготовленные форматы Rust.

План миграции v11 → v12 (аддитивная, идемпотентная, без потери данных):

1. `schemaVersion = 12`; в `onUpgrade` для всех `from < 12` создаются новые
   таблицы через `ensureTable` (`CREATE TABLE IF NOT EXISTS`) и индексы;
   существующие таблицы Vault/чата/медиа/бэкапов не переписываются.
2. Новые таблицы (из `PLAN.md`, раздел 3): `media_assets` (UUID, `blake3`
   unique, метаданные/EXIF, координаты, `tier_level` 0/1/2,
   `synced_local_pc`, `synced_tg`, `is_trashed`, `privacy_override`),
   `vec_clip_embeddings`, `face_clusters`, `face_detections`,
   `ai_providers`, `ai_asset_annotations`, `ai_chat_sessions`,
   `ai_chat_messages`, `power_schedules`, `sync_queue_tg`.
3. Векторы: см. раздел 4 — выбрано int8/Packed2-хранение с per-vector
   `scale`; DDL `float[512]` из `sqlite-vec` согласуется через
   версионированную запись `LSV1` и/или отдельную таблицу квантованных
   векторов (см. ниже).
4. Ключи и настройки: переносимые ключи `KvKeys` (расписания питания,
   профиль энергии, Privacy Gate белый список без секретов, выбор провайдеров
   без API-ключей, тема) добавляются в `SettingsBackupService.portableKvKeys`
   (кроме секретов). API-ключи AI, BIP-39-мнемоника/мастер-секрет Telegram,
   ключ шифрования истории буфера — только `SecretStore` / Keystore под
   `crypto_namespace: "lansync"`; в KV и экспорт не попадают.
5. Экспорт/импорт настроек и бэкапы 3-2-1 остаются обратно совместимыми:
   старые `.lsyncbackup` читаются без изменений, новые таблицы не требуют
   перешифровки старых колонок.
6. Проверка миграции: тест `migrations_test.dart` (v11 → v12 на in-memory
   Drift), сохранение всех строк Vault/чата/истории, идемпотентность
   повторного `onUpgrade`, шифрование всех новых текстовых/векторных полей
   (SQLCipher + при необходимости AES-GCM с AAD).

## 4. Векторы: int8-хранение 128/192 байта и согласование с DDL `float[512]`

### Проблема

В `PLAN.md` одновременно указаны «int8-эмбеддинги 128/192 байта (512/768-dim)»
и «согласовать int8-хранение 128/192 байта с DDL-примером `float[512]`».
Арифметически 512 измерений в int8 занимают 512 байт, а 128 байт — это 2 бита
на измерение. Бюджет кэша «~75 МБ на лица/векторы для 30 000 ассетов»
(≈2500 байт/ассет) достижим только при 128/192 байтах на вектор, а не при
512/768.

### Решение

Выбрано **int8-хранение с per-vector `f32` scale** в двух вариантах,
поддерживаемых форматом `LSV1` (`encoding` = 0/1/2):

1. **Полный int8** (`VectorEncoding::Int8`, 1 байт/изм.): 512 байт для 512-dim,
   768 байт для 768-dim + `scale: f32`. Симметричное квантование
   `q = round(v / scale)`, `scale = max|v| / 127`, `q ∈ [-127, 127]`.
   Даёт косинус > 0.9999 и подходит для точного хранения/пересчёта.
2. **Компактный `Packed2`** (`VectorEncoding::Packed2`, 2 бита/изм.): 128 байт
   для 512-dim и 192 байта для 768-dim + `scale: f32`. Коды 2 бит индексируют
   int8-палитру уровней `[-3, -1, 1, 3]`, умноженную на `scale`. Это именно
   те 128/192 байта из бюджета плана; на случайных 512/768-мерных векторах
   косинус восстановленного вектора > 0.85 (проверено тестом).

Выбор между ними: по умолчанию для 30 000 ассетов используется `Packed2`
(128/192 байта), для «горячих»/переиндексируемых лиц и точных пересчётов
допустим полный `Int8` (512/768 байт). Оценка кэша (`lansync_storage::estimate_cache_bytes`)
фиксирует 660 000 000 байт на 30 000 ассетов: 45 МБ метаданных +
75 МБ векторов/лиц/индексов + 540 МБ превью WebP/AVIF 360px (≈629.4 МиБ,
«~660 МБ»).

### Согласование с `sqlite-vec` DDL `float[512]`

- `sqlite-vec` `vec0`-таблица с `float[512]` требует 512 × 4 = 2048 байт на
  вектор и не вмещает 128-байтный компактный формат. Поэтому:
  - каноническое хранение — `BLOB` записи `LSV1` (заголовок 27 байт:
    magic `LSV1`, version `u16=1`, encoding `u8`, dim `u32`, id `u64`,
    scale `f32`, payload_len `u32`; payload; BLAKE3-чексумма 32 байта), с
    проверкой версии/размеров/чексуммы при чтении;
  - для `sqlite-vec` используются либо отдельные `vec0`-таблицы
    `int8[512]`/`int8[768]` (полный int8, 512/768 байт) с `scale` в
    соседней колонке, либо `Packed2` в обычной таблице + декуантование в
    памяти для точного top-k (`lansync_storage::search_packed`).
  - DDL-пример `float[512]` считается **несовместимым по бюджету** и
    отклонён для массового хранения; при необходимости он может
    использоваться как временная/виртуальная проекция для запросов, но не
    как основной формат 30k-кэша. Решение зафиксировано здесь и в
    `docs/PLAN.md` (обновление раздела 3 — следующий шаг).
- Масштаб `scale` хранится рядом с вектором (в записи `LSV1` и в колонке
  `scale REAL` для `vec0`-варианта). Для `Packed2` при нулевом векторе
  `scale=0`, все коды = 0 (декодируется в нули).
- Поиск: `VectorIndex::search_top_k` (f32), `search_int8`, `search_packed` —
  точный косинус (f64-накопление), детерминированный tie-break по `id`.
  Интеграция с `sqlite-vec` (ANN-индекс) появится в слое адаптера; эталонный
  поиск уже проверен тестами на 30k-масштабируемость по памяти (оценка) и
  корректность ранжирования.

## 5. Форматы данных

| Формат                  | Где                         | Структура                                                                                                                                                                                                                                                                                                                                                     |
| ----------------------- | --------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Кадр сжатия `LSZ1`      | `lansync_core::compression` | `"LSZ1"` (4) · level `u8` · uncompressed_len `u64 LE` · BLAKE3(plaintext) 32 · zstd payload. Лимит распаковки по умолчанию 1 ГиБ, проверка размера и BLAKE3.                                                                                                                                                                                                  |
| Запись вектора `LSV1`   | `lansync_storage::record`   | magic 4 · version `u16` · encoding `u8` (0=f32, 1=int8, 2=packed2) · dim `u32` · id `u64` · scale `f32` · payload_len `u32` · payload · BLAKE3 32.                                                                                                                                                                                                            |
| Конверт `LSTG`          | `lansync_tg::envelope`      | magic 4 · version `u8=1` · kind `u8` · flags `u16` · seq_no `u64` · timestamp_secs `i64` · plaintext_len `u32` · pad_block `u32` · nonce 12 · ChaCha20-Poly1305 ciphertext (AAD = заголовок 44 байта). Padding: случайные байты до кратности `pad_block` (4096) + 0..2 случайных дополнительных блока. Чанк по умолчанию 24 МиБ, продакшн-диапазон 16–32 МиБ. |
| Ключи Telegram          | `lansync_tg::keys`          | HKDF-SHA256(salt=`lansync-tg-v1`, IKM=мастер-секрет/64-байтовый BIP-39 seed), info `lansync-tg-v1/k_media` и т. д.; 4 ключа по 32 байта.                                                                                                                                                                                                                      |
| Очередь `sync_queue_tg` | `lansync_tg::queue`         | JSON: `items[{id, asset_id, chunk_index, topic, size_bytes, status, attempts, max_attempts, last_error}]`, `next_id`; статусы `PENDING/UPLOADING/COMPLETED/FAILED`.                                                                                                                                                                                           |
| История буфера          | `lansync_pro::clipboard`    | `nonce(12)                                                                                                                                                                                                                                                                                                                                                    |         | ChaCha20-Poly1305(JSON Vec<ClipboardEntry>, AAD="lansync-continuity-clipboard-v1")`; ≤200 записей. |
| Манифест обновления     | `lansync_pro::updater`      | JSON `UpdateManifest { version, channel, published_at_sec, assets[], signature_hex }`; подписываемый payload — детерминированные строки `lansync-update-manifest-v2`, `version=`, `channel=`, `published_at_sec=`, `asset=name                                                                                                                                | kind    | url                                                                                                | sha256   | size                                           | signature`; Ed25519-подпись 64 байта hex. Подпись ассета — Ed25519 над 32-байтовым SHA-256 digest. |
| RPA-скрипт              | `lansync_pro::rpa`          | JSON `{name, version:1, steps:[{action:"wait"                                                                                                                                                                                                                                                                                                                 | "click" | "type"                                                                                             | "hotkey" | "assert_text", ...}]}`, `deny_unknown_fields`. |
| План приёма             | `lansync_net::ingest`       | `.sync-tmp/<tmp>` → `/YYYY/MM/DD/<hash>[.<ext>]`; при совпадении хеша и неизменных метаданных — dedupe, при изменении метаданных/другом содержимом — `<stem>.conflict-copy[-N].<ext>`.                                                                                                                                                                        |

## 6. Угрозы и меры (дополнение к `docs/THREAT_MODEL.md`)

| Угроза                                                | Мера в Rust                                                                                                                                                                                                                                                                                                                                                                          |
| ----------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| Утечка PII/документов в облако или Telegram-бота      | `PrivacyGate`: `STRICT_LOCAL` блокирует `Destination::Cloud` и `TelegramBot`; вне белого списка — fail-closed `STRICT_LOCAL`; `SANITIZED_CLOUD` требует санитизацию и ресайз 1024; `AiRouter` дополнительно фильтрует облачные/бот-провайдеры при `StrictLocal`.                                                                                                                     |
| Утечка PII в промпте                                  | `mask_pii`: email, карты (Luhn), паспорт РФ, СНИЛС (контрольная сумма), ИНН 10/12 (контрольные суммы), телефоны → `[MASKED]`; невалидные номера не маскируются, чтобы не портить данные; идемпотентно.                                                                                                                                                                               |
| EXIF/GPS/XMP в изображениях                           | `find_metadata_markers` + `strip_metadata` (JPEG APP1/APP13/COM, PNG eXIf/iTXt/tEXt/zTXt XMP) без перекодирования пикселей; ошибки на повреждённых/неподдерживаемых файлах (fail-closed).                                                                                                                                                                                            |
| Подмена провайдера / молчаливый отказ                 | `AiRouter`: строгий порядок приоритета, fallback только на 429/5xx/сеть, 4xx не fallback; cooldown после 3 ошибок; API-ключ только как `api_key_ref`; endpoint облака обязан быть `https://`, локальные — `http://` только loopback.                                                                                                                                                 |
| Перехват/подмена TLS                                  | `TlsFingerprint`: SHA-256 DER, форматы hex/base64/`sha256:`, constant-time сравнение; парсинг без паники на не-ASCII.                                                                                                                                                                                                                                                                |
| Replay/повтор Telegram-команд                         | `ReplayGuard`: UTC ±300 с (strict boundary), строго возрастающий `seq_no`, уникальность nonce (ограниченное окно), отклонение просроченных/будущих/старых/повторных; состояние не меняется при отказе.                                                                                                                                                                               |
| Кража/утечка медиа в Telegram                         | BIP-39 → HKDF доменные ключи; ChaCha20-Poly1305 с AAD-заголовком (seq/тип/время/nonce), случайный padding скрывает точный размер/тип; ключи не логируются (`Debug` без ключей), `zeroize()` для KeyRing.                                                                                                                                                                             |
| Flood/исчерпание квоты                                | Token bucket с FLOOD_WAIT-паузой, экспоненциальный backoff, суточная квота 30 ГиБ (настраиваемая) со сбросом по UTC-дню, очередь с retry/FAILED.                                                                                                                                                                                                                                     |
| Path traversal / коллизии при приёме                  | `safe_join` отклоняет `..`, абсолютные пути, UNC, диски, ADS, зарезервированные имена Windows, хвостовые пробелы/точки, управляющие символы; расширение — только ASCII alnum ≤16; дата валидируется; `.conflict-copy` при коллизиях; BLAKE3-проверка до коммита.                                                                                                                     |
| Подмена обновлений                                    | Ed25519-подпись манифеста (`verify_strict`) и ассета (над SHA-256 digest), SHA-256/размер ассета, https-only URL, безопасные имена, атомарный план (backup → replace → marker) и откат; при сбое цель не повреждена.                                                                                                                                                                 |
| Утечка экрана/буфера/паролей                          | `ScreenPrivacyGate` (менеджеры паролей/банки/DocRadar/STRICT_LOCAL → только локальный VLM); `ContinuityClipboard`: пароли/карты/OTP не синхронизируются и не попадают в историю, затирание системного буфера через 30 с, история шифруется ChaCha20-Poly1305 и не содержит открытого текста; `ScreenRecallBuffer`: чёрный список окон, Panic Lock зачищает буфер и блокирует запись. |
| Несанкционированные действия агента                   | Kill-Switch (Esc×3, Ctrl+Shift+Esc, скачок мыши) латчит срабатывание; опасные действия требуют подтверждения голосом+окном; PTT-автомат ограничивает запись/обработку/озвучку таймаутами и поддерживает отмену/barge-in.                                                                                                                                                             |
| Несанкционированное включение/разблокировка в поездке | `TripGuard`: тревога `unauthorized_boot` (вне ожидаемого окна) и `unauthorized_unlock` уходит в `#control` без секретов; `disarm()` сбрасывает окно.                                                                                                                                                                                                                                 |
| Перегрев/разряд/зависшие процессы                     | `evaluate_telemetry` с валидацией диапазонов; `BatteryGuard` (<20% без зарядки → заморозка и S4); `UserActivityGuard` (ввод за 10 мин отменяет сон, окно 60 с, +30 мин).                                                                                                                                                                                                             |

Остаточные риски: реальные сетевые атаки (MITM на MTProto, spoofing mDNS)
проверяются только адаптерами следующего слоя; облачные провайдеры всё равно
видят отправленный (санитизированный) текст, если пользователь выбрал
`SANITIZED_CLOUD`/`FULL_CLOUD`; эвристики PII/опасных действий и извлечения
задач из встреч не заменяют ручное подтверждение; `Packed2`-квантование
снижает точность поиска по сравнению с float/int8; локальный злоумышленник с
правами пользователя может читать память процесса (вне модели угроз).

## 7. Лицензии моделей и библиотек

Крейты распространяются под MIT (как и репозиторий). Зависимости workspace
(все — permissive, без GPL/AGPL в обязательном дереве):

| Зависимость                                         | Лицензия                                                                          |
| --------------------------------------------------- | --------------------------------------------------------------------------------- |
| `blake3`                                            | Apache-2.0 OR MIT OR CC0-1.0 (крейт: CC0-1.0 OR Apache-2.0)                       |
| `zstd` / `zstd-sys` (libzstd)                       | `zstd` crate MIT; libzstd BSD-3-Clause OR GPL-2.0 (выбран BSD-3)                  |
| `serde`, `serde_json`, `thiserror`, `regex`, `rand` | MIT OR Apache-2.0                                                                 |
| `chacha20poly1305`, `hkdf`, `sha2`, `bip39`         | MIT OR Apache-2.0 (bip39 — MIT/Apache-2.0, проверить `LICENSE` конкретной версии) |
| `ed25519-dalek` / `curve25519-dalek`                | BSD-3-Clause                                                                      |
| `sha2`, `digest`, `generic-array`                   | MIT OR Apache-2.0                                                                 |

Модели (не входят в репозиторий, скачиваются пользователем/менеджером
моделей — лицензии фиксируются в UI перед загрузкой):

| Модель                                       | Лицензия (проверять при публикации)                                                                                                             |
| -------------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------- |
| Qwen2.5-VL-7B / Qwen3-VL / Qwen3 (Qwen Team) | Apache-2.0                                                                                                                                      |
| Gemma-3 (Google)                             | Gemma Terms of Use (не OSI; ограничения использования)                                                                                          |
| SigLIP (Google)                              | Apache-2.0                                                                                                                                      |
| SCRFD (InsightFace)                          | MIT (код); предобученные веса InsightFace — некоммерческое исследование, для продукта требуется переобучение/проверка лицензии                  |
| ArcFace / InsightFace weights                | MIT для кода; веса — ограниченная лицензия (проверить перед поставкой)                                                                          |
| Whisper (OpenAI) / whisper.cpp               | MIT (веса и код)                                                                                                                                |
| sherpa-onnx / onnxruntime                    | Apache-2.0 / MIT                                                                                                                                |
| Piper TTS                                    | MIT                                                                                                                                             |
| openWakeWord                                 | Apache-2.0                                                                                                                                      |
| FFmpeg, libvips                              | LGPL-2.1+/GPL (FFmpeg при сборке с GPL-компонентами) / LGPL-2.1 — динамическая линковка/отдельные бинарники, юридическая проверка перед релизом |
| `ort`, `sqlite-vec`                          | MIT OR Apache-2.0 / MIT OR Apache-2.0                                                                                                           |

Подробный список доноров и лицензий — `docs/DONORS.md`.

## 8. Что реально реализовано на Rust, а что — следующий слой

### Реализовано и покрыто тестами (283 теста, 9 крейтов)

- `lansync_core`: BLAKE3 (векторы, поток, файл), FastCDC (свойства, потоковый
  чанкер, границы, детерминизм, дайджесты), `LSZ1` zstd-сжатие/распаковка
  (уровни 3/1, порча, лимиты, decompression-bomb).
- `lansync_storage`: int8/Packed2 квантование 512/768, косинус, L2, top-k,
  оценка 660 МБ, `LSV1` (все кодировки, порча/версии/чексуммы).
- `lansync_net`: план приёма и все ветки (rename/dedupe/conflict-copy),
  валидация путей/расширений/дат/хешей, resume, pinning (hex/base64/cert),
  WoL (102 байта, MAC), token bucket (включая обратный ход часов).
- `lansync_power`: cron-парсер/матчер/next_after (включая leap day и
  невозможные даты), interval/one-time, длительности 5–960 мин, три политики,
  S4/S0-S3/S5, `UserActivityGuard` (все ветки: 10 мин, 60 с, сброс, +30 мин,
  отмена), `BatteryGuard` (границы 19/20, зарядка), 3 энергопрофиля.
- `lansync_tg`: BIP-39 векторы (включая официальный seed с passphrase
  `TREZOR`), RFC 5869 HKDF вектор, domain separation и zeroize, ChaCha20-Poly1305
  roundtrip/AAD-подмена/чужой ключ/random padding/имена/метаданные,
  anti-replay (все границы ±300 с, старые/повторные seq/nonce), квоты/очередь
  (5 топиков, retry/FAILED/JSON).
- `lansync_vision`: метрики (чекерборд vs размытие, тёмные пороги, глаза),
  dedupe/серии (dHash+vHash+aHash+гистограмма, группировка), инкрементальный
  DBSCAN (шум→кластер, чужие кластеры, слияние мостом, граница порога,
  детерминизм), NMS (IoU=0.4 граница, tie-break), производные (WebP/AVIF/
  видео-превью, без апскейла).
- `lansync_ai`: Privacy Gate (STRICT_LOCAL блокирует облако/ботов, override,
  белый список, fail-closed), PII-маскирование (паспорт, карта Luhn,
  СНИЛС/ИНН с чексуммами, телефоны, email, негативы), JPEG/PNG EXIF/XMP
  обнаружение и удаление, AiRouter (15 провайдеров, 429/5xx/network fallback,
  отсутствие fallback на 400/401, rate limit, cooldown, health/stats,
  STRICT_LOCAL), SSE (побайтовое дробление UTF-8, `[DONE]`, delta OpenAI/Gemini),
  выбор модели (Qwen2.5-VL-7B на 6 ГБ VRAM: GpuOnly headroom 0.4 ГБ; hybrid/CPU;
  NoFittingModel).
- `lansync_agent`: Kill-Switch (все три триггера, окно, repeat, reset),
  классификатор действий/команд (RU/EN, приоритет админа, Other→текст),
  Set-of-Mark (сетка, нумерация, normalized→screen, DPI 1.5, отрицательный
  origin, hit-test, ошибки), экранный Privacy Gate, PTT (все состояния,
  таймауты, отмена, barge-in, ошибки переходов).
- `lansync_pro`: Screen Recall (7–14 дней, dedupe, blacklist, лимиты, Panic
  Lock), Scribe (2 канала, задачи/сроки/тезисы, экспорт), KVM (бюджет 149.9 vs
  150, curtain, энкодер/битрейт), Clipboard (фильтр, 30 с wipe, 200 записей,
  AEAD-blob, 4 типа, валидация), RPA (JSON, валидация, 2 с бюджет, 0 токенов),
  Trip Guard (пороги/границы, boot/unlock/окно, hot folders), Self-Updater
  (Ed25519 манифест/ассет, SHA-256, подмена, атомарная замена, сбой+откат,
  Android-план).

### Требует целевого оборудования / следующего слоя (честно не реализовано здесь)

| Компонент                                                                                                                                | Почему и что нужно                                                                                                                                     |
| ---------------------------------------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `flutter_rust_bridge` v2 + cargokit, плагин Flutter, OmniCore SDK                                                                        | Генерация bindings и сборка Windows x64/Android ARM64 требуют Flutter-плагина и NDK; в этой задаче запрещено менять `pubspec.*`.                       |
| `grammers` + rustls (MTProto 2.0)                                                                                                        | Сетевой клиент Telegram, тестовый аккаунт, хранение сессии в защищённом хранилище, загрузка 2–4 ГБ чанков; здесь готовы конверты/ключи/replay/очередь. |
| `axum` + `quinn` (HTTP/3 QUIC), HTTP/2 TLS 1.3, `mdns-sd`, `iroh`                                                                        | Транспорт/дискавери/P2P hole punching; здесь — чистые планы приёма, resume, pinning, WoL, лимитер.                                                     |
| `ort` DirectML/CUDA, SigLIP/SCRFD/ArcFace, FFmpeg/libvips                                                                                | GPU-инференс/генерация превью; здесь — метрики, DBSCAN, NMS, план производных, бюджет VRAM.                                                            |
| `whisper.cpp`/`sherpa-onnx`/Piper/openWakeWord, WASAPI loopback                                                                          | STT/TTS/wake word и захват 2 каналов; здесь — модель протокола и PTT.                                                                                  |
| `xcap`, `uiautomation-rs`, `enigo`, `rdev`, `arboard`                                                                                    | Захват экрана/UI-дерево/ввод/буфер; здесь — Set-of-Mark, Privacy Gate, фильтр/история, RPA-план.                                                       |
| Windows Session 0 service (`windows-service`, `PowrProf.dll`, `SetThreadExecutionState`, `GetLastInputInfo`, `ITaskService`, `powercfg`) | Требует Windows-службу с правами LocalSystem и реального S4/wake-цикла; здесь — расписания/политики/guard'ы.                                           |
| NVENC/Media Foundation, KVM-стриминг                                                                                                     | Требует Windows GPU и Android-клиента; здесь — бюджет задержки и curtain.                                                                              |
| `notify`, `sysinfo`, `self_replace` (Windows `MoveFileEx`)                                                                               | Реальные hot folder/телеметрия/атомарная замена; здесь — контракт `SelfReplacer`, симулятор ФС и правила.                                              |
| SQLCipher/Drift v11→v12, `sqlite-vec` static build, Android Keystore/WorkManager/MediaStore                                              | Изменения `lib/core/database` и Android-кода запрещены рамками этой задачи; план миграции и формат векторов зафиксированы выше.                        |
| Реальные E2E-тесты (Windows↔Android, физический S4, 2 ГБ через MTProto, 6 ГБ VRAM)                                                       | Нет оборудования/аккаунтов в окружении; отмечено в `docs/PLAN.md` как Stop-Gate с внешними блокерами.                                                  |

## 9. Последствия и проверка

- Workspace собирается на Windows без MSVC/специальных SDK: `cargo test
--workspace` — 283 теста, 0 failed; `cargo clippy --workspace --all-targets
-- -D warnings` — 0 предупреждений; `cargo fmt --all -- --check` — чисто.
- Зависимости ограничены `blake3`, `zstd`, `serde`/`serde_json`, `thiserror`,
  `rand`, `chacha20poly1305`, `hkdf`, `sha2`, `bip39`, `ed25519-dalek`,
  `regex`. Тяжёлые `grammers`/`ort`/`axum`/`quinn`/`iroh`/`windows-sys` не
  подключены — адаптеры следующего слоя описаны в таблице выше.
- Следующие шаги: Flutter-плагин (`flutter_rust_bridge` v2), миграция Drift
  v11→v12, адаптеры (сеть/GPU/Windows Session 0), обновление `docs/PLAN.md`
  (раздел 3 по векторам) и `docs/THREAT_MODEL.md` по итогам адаптеров.
