# Интеграция донорских идей и UX в LAN Sync v2.0

Документ фиксирует, какие идеи открытых проектов (доноров) **реально
включены в продукт** в V2-хабе (`V2HubDialog`), а какие остаются адаптерами или
внешним слоем. Политика заимствования прежняя (см. `docs/DONORS.md`): код
доноров не копируется и не линкуется, используются только идеи, форматы и
UX-паттерны; лицензии доноров указаны для прозрачности и требуют повторной
проверки перед релизом.

## 1. Что появилось в продукте (R1/R2/R3)

| Область                | Что сделано                                                                                                                                                                                                                                                                                                     | Где                                                                   |
| ---------------------- | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| Донорский сервис       | `DonorFeatureService`: умные альбомы, инсайты медиатеки, здоровье устройств, шаблоны промптов, подсказки Nearby, быстрые действия, матрица доноров                                                                                                                                                              | `lib/v2/donors/donor_feature_service.dart`, поле `V2Services.donors`  |
| Раздел «Доноры»        | Матрица с поиском/фильтром статуса, умные альбомы с переходом в галерею, инсайты и health, здоровье устройств, шаблоны промптов с переходом в AI-помощник, быстрые действия и подсказки Nearby                                                                                                                  | `lib/ui/v2/donor_section.dart`                                        |
| Раздел «Система»       | Launcher-иконка `classic/teal/dark` через `activity-alias` с подтверждением, OEM-фон (15–1440 мин, charging/unmetered, подсказки бренда, автозапуск/батарея/exemption), статус FGS звонка без запуска; на не-Android — состояние «Доступно на Android»                                                          | `lib/ui/v2/system_section.dart`, `lib/v2/platform/*`                  |
| Менеджер моделей       | URL загрузки локальной модели сохраняется в KV (`v2_local_model_urls_v1`, без секретов), валидируется `http(s)://host`, реально скачивается через `HttpModelDownloader`/`ModelArtifactDownloader` в каталог поддержки с прогрессом/отменой/ошибками; кнопка «Проверить Ollama / LM Studio» и результат проверки | `lib/ui/v2/ai_center_section.dart`, `lib/v2/ai/ai_router_engine.dart` |
| Галерея (Immich-style) | Поиск по имени/метаданным/OCR (`offlineMedia.search`), секция умных альбомов, режим альбома с пагинацией (`donors.albumAssets`), кнопка сброса альбома                                                                                                                                                          | `lib/ui/v2/offline_gallery_section.dart`                              |
| AI-помощник            | Чипы шаблонов промптов (Open WebUI/LibreChat/Jan), подстановка промпта при переходе из «Доноров», локализация промпта                                                                                                                                                                                           | `lib/ui/v2/gallery_assistant_section.dart`                            |
| Telegram               | Карточки метрик статуса (согласие/очередь/ошибки/завершено) и очереди с прогрессом — в духе KDE Connect/Open WebUI                                                                                                                                                                                              | `lib/ui/v2/telegram_section.dart`                                     |
| ПРО                    | Бейджи категорий модулей в карточках                                                                                                                                                                                                                                                                            | `lib/ui/v2/pro_modules_section.dart`                                  |
| Визуальная система V2  | Градиентный hero-заголовок хаба, `V2HeroCard`, `V2ActionTile`, `V2MetricTile`/`V2TileGrid`, токены из `LanSyncThemeTokens` с fallback, плавные переходы с reduce motion, Semantics, адаптив 320dp–4K                                                                                                            | `lib/ui/v2/v2_common.dart`, `lib/ui/v2/v2_hub_dialog.dart`            |
| Тесты                  | Сервис: `test/v6_donors_service_test.dart`; UI: `test/v6_v2_ui_donors_test.dart`, `test/v6_v2_ui_system_test.dart`, `test/v6_v2_ui_models_test.dart`                                                                                                                                                            | `test/v6_*`                                                           |

## 1.1. Нативные донорские крейты v7.0.0 (реально скопированы и скомпилированы)

`rust/crates/lansync_native` — cdylib, который компилирует исходники донорских
крейтов и подключается к Flutter через `dart:ffi`
(`lib/v2/native/native_donor_bridge.dart`):

- `arboard 3.7.0` (1Password/arboard, MIT OR Apache-2.0) — буфер обмена
  (`readClipboardText`/`writeClipboardText`, C ABI `lansync_native_clipboard_*`);
- `sysinfo 0.30.13` (GuillaumeGomez/sysinfo, MIT) — телеметрия
  (`lansync_native_telemetry_json`, `DonorFeatureService.nativeTelemetry()`):
  CPU/RAM/диски/процессы;
- `notify 6.1.1` (notify-rs/notify, CC0-1.0/MIT) — горячие папки
  (`HotFolderWatcher`/`SharedWatcher`, реальные события ФС);
- `self-replace 1.5.1` (mitsuhiko/self-replace, Apache-2.0) — атомарная замена
  бинарника (`replace_current_executable`).

Сборка: `cargo build --release -p lansync-native`; в CI DLL собирается в
`Analyze & tests`, `Windows x64` и `Release`, копируется рядом с
`lan_sync.exe` и попадает в ZIP/установщик/MSIX. Тесты:
`cargo test -p lansync-native` (7), `test/v7_native_donor_bridge_test.dart`
(реальная загрузка DLL, телеметрия, clipboard, fallback). Исходники крейтов
не переписывались — используются как есть через Cargo.lock.

## 2. Матрица доноров

Статусы честные:

- **implemented** — логика/UX реально работают в продукте на реальных данных.
- **adapter** — в продукте есть контракт/адаптер или логика, но нативная
  часть/транспорт ещё не подключены (см. ограничения ниже).
- **external** — внешний продукт/бинарник/сервис, который не входит в
  поставку; в продукте есть только его проверка или идея UX.

| Донор                               | Лицензия                     | Фича / UX                                                                                                      | Файлы / сервисы                                                                                                              | Статус      |
| ----------------------------------- | ---------------------------- | -------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------------------------------------------------------------- | ----------- |
| Immich                              | AGPL-3.0                     | Умные альбомы, инсайты медиатеки и поиск по галерее (код AGPL не заимствован — только UX-идеи)                 | `lib/v2/donors/donor_feature_service.dart`, `lib/ui/v2/donor_section.dart`, `lib/ui/v2/offline_gallery_section.dart`         | implemented |
| Syncthing                           | MPL-2.0                      | Докачка, конфликтные копии и health медиатеки                                                                  | `lib/v2/media/offline_media_repository.dart`, `lib/sync/engine/sync_engine.dart`, `lib/v2/donors/donor_feature_service.dart` | implemented |
| LocalSend                           | MIT                          | Быстрая отправка файлов и подсказки Nearby (протокол LocalSend не встроен; действия ведут к LAN-передаче)      | `lib/v2/donors/donor_feature_service.dart`, `lib/ui/v2/donor_section.dart`                                                   | adapter     |
| KDE Connect                         | GPL-2.0                      | Буфер обмена, уведомления и здоровье устройств (только идеи и UX; транспорт — собственный E2EE)                | `lib/v2/pro/continuity_clipboard_service.dart`, `lib/v2/donors/donor_feature_service.dart`                                   | adapter     |
| Open WebUI                          | BSD-3-Clause                 | AI-центр, шаблоны промптов и провайдеры                                                                        | `lib/ui/v2/ai_center_section.dart`, `lib/ui/v2/gallery_assistant_section.dart`, `lib/v2/donors/donor_feature_service.dart`   | implemented |
| LibreChat                           | MIT                          | SSE-стриминг, fallback-цепочка и шаблоны                                                                       | `lib/v2/ai/ai_router_engine.dart`, `lib/ui/v2/gallery_assistant_section.dart`                                                | implemented |
| Jan                                 | Apache-2.0                   | Локальный AI-хаб, подбор моделей и проверка серверов                                                           | `lib/v2/ai/ai_router_engine.dart`, `lib/ui/v2/ai_center_section.dart`                                                        | implemented |
| Bitwarden / Vaultwarden             | GPL-3.0                      | Zero-knowledge Vault, passkeys и автозаполнение (идеи модели; исходный код не копировался)                     | `lib/vault/`, `lib/vault/vault_bridge_service.dart`, `lib/ui/vault_ui/`                                                      | implemented |
| KeePassXC                           | GPL-2.0/GPL-3.0              | Автоочистка буфера и защита окон с паролями                                                                    | `lib/v2/pro/continuity_clipboard_service.dart`, `lib/v2/agent/screen_privacy.dart`                                           | adapter     |
| Ollama                              | MIT                          | Автообнаружение и проверка `127.0.0.1:11434`                                                                   | `lib/v2/ai/ai_router_engine.dart`, `lib/ui/v2/ai_center_section.dart`                                                        | implemented |
| LM Studio                           | Proprietary (freeware)       | Проверка локального сервера `127.0.0.1:1234` (закрытый внешний продукт; проверка только по HTTP)               | `lib/v2/ai/ai_router_engine.dart`, `lib/ui/v2/ai_center_section.dart`                                                        | external    |
| llama.cpp                           | MIT                          | Каталог GGUF Q4_K_M, план VRAM/RAM и загрузка по URL (инференс-рантайм не встроен; доступен локальный сервер)  | `lib/v2/ai/ai_router_engine.dart`, `lib/ui/v2/ai_center_section.dart`                                                        | adapter     |
| mistral.rs                          | MIT                          | Провайдер и бюджет VRAM (внешний локальный сервер, код не заимствовался)                                       | `lib/v2/ai/ai_router_engine.dart`                                                                                            | external    |
| sqlite-vec                          | MIT OR Apache-2.0            | Векторный индекс и int8-эмбеддинги (при отсутствии расширения — точный int8-fallback)                          | `lib/v2/media/vector_index.dart`, `lib/v2/media/offline_media_repository.dart`                                               | implemented |
| FFmpeg                              | LGPL/GPL (зависит от сборки) | Видео-превью и извлечение кадров (внешний бинарник не входит в поставку)                                       | `lib/v2/ai/ai_gallery_service.dart`, `lib/v2/media/media_derivatives_service.dart`                                           | external    |
| libvips                             | LGPL-2.1                     | WebP-превью 360px и дедупликация (контракт производных; libvips-адаптер — следующий слой)                      | `lib/v2/media/media_derivatives_service.dart`                                                                                | adapter     |
| Tantivy                             | MIT                          | Поиск по OCR и истории Screen Recall                                                                           | `lib/v2/pro/screen_recall_service.dart`                                                                                      | adapter     |
| tauri-plugin-updater / self_replace | MIT OR Apache-2.0            | Self-updater: Ed25519, SHA-256 и атомарная замена (OS-адаптер замены бинарника — следующий слой)               | `lib/v2/pro/self_updater_service.dart`, `lib/v2/pro/pro_modules.dart`                                                        | adapter     |
| grammers                            | MIT OR Apache-2.0            | E2EE Telegram-мост: очередь, топики и крипто (реальный MTProto-транспорт — контракт `NativeTelegramTransport`) | `lib/v2/telegram/telegram_bridge_service.dart`, `lib/v2/telegram/telegram_protocol.dart`                                     | adapter     |
| iroh                                | MIT OR Apache-2.0            | P2P-транспорт для Clipboard и KVM                                                                              | `lib/v2/pro/continuity_clipboard_service.dart`, `lib/v2/pro/kvm_service.dart`                                                | adapter     |
| whisper.cpp                         | MIT                          | Локальный STT голосового агента                                                                                | `lib/v2/agent/voice_screen_agent.dart`                                                                                       | adapter     |
| Windows Session 0 service           | MIT OR Apache-2.0            | Автономное питание ПК и пробуждение по расписанию                                                              | `lib/v2/power/power_management_service.dart`, `lib/v2/platform/windows_power_bridge.dart`                                    | adapter     |
| RustCrypto                          | Apache-2.0 OR MIT            | ChaCha20-Poly1305, HKDF и BLAKE3                                                                               | `lib/v2/telegram/telegram_crypto.dart`, `lib/v2/telegram/blake3.dart`                                                        | implemented |

Дополнительные источники и лицензии (Rust-крейты, модели, утилиты) — в
`docs/DONORS.md` и `docs/ADR-002-lansync-v2-native-core.md`. Матрица в UI
строится из `DonorFeatureService.donorMatrix()` и совпадает с таблицей выше.

## 3. Как устроены донорские данные

`DonorFeatureService` работает поверх `AppDatabase` и `OfflineMediaRepository`
без заглушек и без секретов:

- `smartAlbums()` — один проход по активным `media_assets`: типы
  (`photos/videos/screenshots/documents/audio`), избранное (`pinned`),
  геолокация, `synced`/`pending`, годы и месяцы (UTC); считает `count`,
  `totalBytes`, `latestAtMs`, `coverAssetId`/`coverPreviewPath`; сортировка
  `date/count/name`, лимит 1..200.
- `albumAssets(album, limit, offset)` — страница ассетов альбома с тем же
  предикатом и keyset-сортировкой по дате.
- `mediaInsights()` — агрегаты из SQL-счётчиков `OfflineMediaRepository.counts()`
  плюс точечные подсчёты (синхронизация, геолокация, скриншоты) и health-отчёт
  (score 0..100, проблемы `trash_not_empty`, `pending_sync`, `no_backup_copy`,
  `verified_missing`, `all_trashed`).
- `deviceHealth()` — `PairedDevices` + `TransferHistory` + `SyncLogs`:
  онлайн по `lastSeenAt` в окне 5 минут и отсутствию отзыва, последняя
  синхронизация (max из `lastSyncAt` и передач), активные/ошибки/завершённые
  передачи, роль/доверие, политика сети, маршрут, коды проблем. Публичные
  ключи, IP-адреса и секреты в результат не попадают.
- `promptTemplates()` — 6 безопасных шаблонов (фото, документы, протокол
  встречи, дубликаты, скриншот, видео) с источниками Open WebUI/LibreChat/Jan.
- `nearbyShareHints()` / `quickActions()` — реальные `actionId`, которые UI
  мапит на переходы в разделы, прокрутку к здоровью устройств, копирование
  сводки медиатеки в буфер и открытие AI-моделей.
- `donorMatrix()` — 23 записи с лицензиями, файлами, статусом и честными
  примечаниями.

## 4. Честные ограничения

- Нативные адаптеры из раздела «adapter» (реальный MTProto grammers,
  flutter_rust_bridge, ort DirectML/CUDA, whisper.cpp, WASAPI, xcap/UIA/enigo,
  self_replace, iroh, Windows Session 0, libvips/Tantivy) по-прежнему не
  подключены — это следующие слои; матрица и UI не выдают их за готовые.
- `flutter analyze`/`flutter test` на хосте Windows не проверяют реальное
  поведение Android-каналов launcher/OEM/FGS на устройстве; UI покрыт
  widget-тестами с mock-каналом `lan_sync/native`, а ручная приёмка на
  Android 10–15 остаётся в `docs/E2E_CHECKLIST.md`.
- Подсказки OEM-бренда (`OemBackgroundHints.steps`) приходят из
  платформенного сервиса `lib/v2/platform/oem_background_service.dart` и
  показываются как есть; их тексты не входят в словари `lib/l10n` (сервис
  вне UI-слоя) — при необходимости их локализация делается отдельным шагом
  вместе с нативными строками.
- Загрузка локальной модели скачивает файл по прямому URL (HTTP/HTTPS) в
  каталог поддержки приложения; запуск инференса остаётся за Ollama /
  LM Studio / llama.cpp-сервером. URL хранится в KV `v2_local_model_urls_v1`
  без секретов; ключи провайдеров по-прежнему только в `SecretStore`.
- Видео-превью/OCR требуют внешнего `ffmpeg`/нативных каналов; без них
  функции деградируют до контракта/ошибки, как и раньше.
- Лицензии доноров (особенно AGPL/GPL: Immich, KDE Connect, Bitwarden,
  KeePassXC, FFmpeg) требуют повторной сверки перед распространением
  сборок с дополнительными адаптерами; веса моделей в репозиторий не входят.
