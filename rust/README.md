# LAN Sync v2.0 — нативный Rust workspace

Чистый Rust 2021 workspace для нативных модулей LAN Sync v2.0 (личное облако,
автономное питание ПК, E2EE Telegram-мост, локальный компьютерный интеллект,
гибридный AI-роутер, голосовой/экранный помощник и «Экосистема ПРО»).

Продукт **не использует** Python, Node.js/Electron, Docker или WSL2: только
Rust/C/C++/Kotlin/Flutter и FFI. В этом workspace нет `unsafe`
(`#![forbid(unsafe_code)]` во всех крейтах), платформенных вызовов и внешних
сервисов — только детерминированная проверяемая логика и криптография.

## Команды

```powershell
$env:Path = "C:\Users\thods\.cargo\bin;" + $env:Path
cd D:\NahemShare\rust
cargo fmt --all -- --check
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
```

## Крейты

| Крейт             | Что реализовано                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                        |
| ----------------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `lansync_core`    | BLAKE3 (байты/поток/файл, constant-time verify), FastCDC (min 512 КиБ / avg 2 МиБ / max 8 МиБ, детерминированная гир-таблица, потоковый чанкер, дайджесты чанков), zstd-кадр `LSZ1` с адаптивным уровнем (3, при CPU > 80% — 1), BLAKE3-целостностью и лимитом распаковки.                                                                                                                                                                                                                                                                                                                             |
| `lansync_storage` | int8-квантование (512/768 байт) и компактный `Packed2` 2-бит/int8-палитра (128/192 байта для 512/768 dim) с `f32` scale, L2-нормализация, косинусная близость, точный top-k (f32/int8/packed), оценка кэша 30 000 ассетов = 660 МБ, версионированный формат записи `LSV1` с BLAKE3-контрольной суммой.                                                                                                                                                                                                                                                                                                 |
| `lansync_net`     | Планирование приёма `.sync-tmp` → BLAKE3 → атомарный rename в `/YYYY/MM/DD/<hash>.<ext>`, `.conflict-copy` при коллизиях/изменении метаданных, безопасная валидация путей/расширений (traversal, Windows reserved names, ADS), resume-план чанков по offset, TLS SHA-256 pinning (hex/base64, constant-time), WoL Magic Packet (102 байта), token bucket.                                                                                                                                                                                                                                              |
| `lansync_power`   | Cron 5 полей (`*`, списки, диапазоны, шаги, `7`=вс, OR-семантика dom/dow), interval/one-time расписания, следующее срабатывание, `active_duration_minutes` 5 мин–16 ч, `SMART_SYNC_WITH_CAP` (grace 3 мин, активный трафик продлевает до потолка), `FIXED_WINDOW`, `STAY_AWAKE`, цели S4/S0-S3/S5, `UserActivityGuard` (ввод за 10 мин отменяет сон, окно подтверждения 60 с, сброс таймера при вводе, продление +30 мин), `BatteryGuard` (<20% → заморозка и принудительный S4), энергопрофили Дом/Работа/Поездка.                                                                                    |
| `lansync_tg`      | BIP-39 (12/24 слова, PBKDF2-HMAC-SHA512 seed), HKDF-SHA256 ключи `k_media/k_index/k_control/k_ai_vault` с domain separation, ChaCha20-Poly1305 конверты `LSTG` (nonce, seq, UTC, AAD-заголовок, случайный padding кратно блоку, чанки 16–32 МиБ / настраиваемые), шифрование имён/метаданных, anti-replay (seq, nonce, UTC ±300 с), token bucket + FLOOD_WAIT/backoff, суточная квота 30 ГиБ, очередь `sync_queue_tg` и 5 топиков.                                                                                                                                                                     |
| `lansync_vision`  | Grayscale-метрики (Laplacian variance, яркость, доля тёмных, оценка открытых глаз по признакам), дедупликация серий (горизонтальный/вертикальный dHash + average hash + гистограмма, группировка), инкрементальный DBSCAN (cosine ≥ 0.62, шум, новые кластеры, слияние), NMS IoU 0.4, L2-нормализация, план производных (WebP 360px q75, AVIF 360px q60, видео-превью до 4 с).                                                                                                                                                                                                                         |
| `lansync_ai`      | Privacy Gate (`STRICT_LOCAL`/`SANITIZED_CLOUD`/`FULL_CLOUD`, белый список, запрет облака/ботов для STRICT_LOCAL, ресайз 1024), детерминированное маскирование PII (email, карты с Luhn, паспорт РФ, СНИЛС/ИНН с чексуммами, телефоны → `[MASKED]`), поиск и удаление EXIF/XMP/IPTC/COM в JPEG/PNG, `AiRouter` (15 типов провайдеров, fallback по приоритету на 429/5xx/сети, rate limit, health/latency/tokens/errors, cooldown), SSE-парсер (`data:`, `[DONE]`, частичные/многобайтовые чанки, дельты OpenAI/Gemini), выбор локальной модели по VRAM/RAM (Qwen2.5-VL-7B Q4_K_M на 6 ГБ VRAM без OOM). |
| `lansync_agent`   | Kill-Switch (Esc×3 за окно, Ctrl+Shift+Esc, скачок мыши), классификатор опасных действий (удаление/отправка/пароль/оплата/админ-команда → голос+окно), Set-of-Mark сетка и координаты (мультимониторы, отрицательные origin, DPI), экранный Privacy Gate (менеджеры паролей/банки/DocRadar/STRICT_LOCAL → только локальный VLM), голосовой PTT state machine с таймаутами и barge-in.                                                                                                                                                                                                                  |
| `lansync_pro`     | 7 модулей: Screen Recall (буфер 7–14 дней, dedupe по хэшу, чёрный список, Panic Lock), Meeting Scribe (2 канала, тезисы/задачи/сроки, экспорт Markdown/JSON/DocRadar), Zero-Lag KVM (бюджет <150 мс, Privacy Curtain, энкодер/битрейт), Continuity Clipboard (фильтр паролей/карт/кодов, затирание через 30 с, ChaCha20-Poly1305 история 200 записей, 4 типа), Visual RPA (JSON-шаги с ID, валидация, 2 с, 0 токенов LLM), Trip Guard/телеметрия/hot folders, Self-Updater (Ed25519 манифест/ассет, SHA-256, атомарный план/откат, контракт `SelfReplacer`).                                           |

## Ограничения (честно)

Реализована и покрыта тестами **вся чистая логика и криптография**. Сетевые,
GPU- и ОС-адаптеры требуют целевого оборудования/следующего слоя и в этом
workspace намеренно не тянутся (чтобы сборка оставалась быстрой и проходила на
Windows и Linux без специальных SDK):

- `flutter_rust_bridge` v2 + cargokit и OmniCore SDK — интеграционный слой
  Flutter/Android (в этом репозитории не добавлялись).
- Telegram MTProto (`grammers` + rustls) — принимает готовые конверты `LSTG`.
- `ort` (DirectML/CUDA), SigLIP/SCRFD/ArcFace/whisper.cpp/sherpa-onnx/Piper/
  openWakeWord — инференс-адаптеры; здесь метрики, DBSCAN, NMS, бюджеты.
- HTTP/3 QUIC (`axum` + `quinn`), `iroh`, `mdns-sd` — транспорт; здесь
  планирование приёма, resume, pinning, WoL, лимитер.
- Windows Session 0 service (`windows-service`, `PowrProf.dll`,
  `SetThreadExecutionState`, `GetLastInputInfo`, `ITaskService`), `xcap`,
  `uiautomation-rs`, `enigo`, `rdev`, WASAPI, NVENC/Media Foundation, `arboard`,
  `self_replace`, `notify`, `sysinfo` — платформенные адаптеры; контракты и
  решения реализованы и протестированы без платформенных вызовов.
- `sqlite-vec`/SQLCipher/Drift-миграция v11→v12 — зона `lib/core/database`
  (в этой задаче не редактировалась); формат векторов и оценка объёма
  подготовлены в `lansync_storage`, план — в `docs/ADR-002`.

См. `docs/ADR-002-lansync-v2-native-core.md` и `docs/DONORS.md`.
