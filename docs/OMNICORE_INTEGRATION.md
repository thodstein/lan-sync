# Интеграция LAN Sync ↔ OmniCore (Host IPC Contract Freeze v1.0)

Состояние на 02.01.2027. LAN Sync — самостоятельный продукт: **Standalone —
основной и полнофункциональный режим**, без OmniCore. Режим модуля
(`omnicore_host`) — опциональная надстройка, которая при наличии хоста
подключает его общие функции. Сопряжение (живой E2E, установка Session 0
службы, переключение `v2_services.dart` на `omnicore_host`) отложено до
готовности OmniCore-стороны (см. `docs/PLAN.md`, §1.1 L4).

## 1. Проверенное состояние хоста OmniCore (01.01.2027)

- Репозиторий: `https://github.com/thodstein/OmniCore`, локально `D:\OmniCore`
  (`c254551`): 25 Rust-крейтов, 68 Rust-тестов, Flutter SDK/theme/hub 4/6/1.
- `omnicore_host_service --foreground` слушает named pipe
  `\\.\pipe\OmniCoreHost_v1`; кадры — **4-байтная big-endian длина** + UTF-8
  JSON-RPC 2.0, лимит кадра 16 МиБ (в `docs/CONTRACTS.md` OmniCore ошибочно
  указан little-endian — код `protocol.rs` пишет `to_be_bytes`).
- Доступные методы (Contract Freeze v1.0):
  `core.heartbeat`, `core.registerModule`, `core.unregisterModule`,
  `core.listModules`, `core.requestCryptoKey`, `core.vram.acquireLock`,
  `core.vram.releaseLock`, `core.vram.status`, `core.events.publish`,
  `core.panicLock`, `core.keymap.list`, `core.notify.broadcast` (server-push).
- Манифест хоста (snake_case): `crypto_namespace` обязан равняться
  `omnicore-mod-<module_id>` (для LAN Sync — `omnicore-mod-lansync`);
  `privacy_default` — скаляр (`AirgappedLocalOnly | StrictLocal |
PiiRedactedCloud | OpenCloudAllowed`), `risk_level` — `READ_ONLY |
MUTATING_LOCAL | EXTERNAL_SIDE_EFFECT | DESTRUCTIVE`, `telegram_topics` —
  объекты `{topic_tag, description}`, обязательны `display_name`, `tools`,
  `hot_folders`, `voice_intents`, `rpa_macros`.
- `core.requestCryptoKey` возвращает **только `key_fingerprint`** (ключевой
  материал не экспортируется — Zero-Knowledge).
- VRAM: `working_limit_mb` 5324, `reserved_dwm_mb` 820, `total_hardware_mb`
  6144; аренда — `lease {lease_id, module_id, priority, allocated_mb, purpose,
acquired_at_ms, last_used_at_ms}`; эксклюзивных аренд IPC не поддерживает.
- `core.panicLock` → `receipt {elapsed_micros, master_dek_cleared, reason,
subscribers_notified, zeroized_keys}`, всем подключённым клиентам приходит
  `core.notify.broadcast {alert:"PANIC_LOCK", reason, triggered_at_ms}`, после
  чего `core.heartbeat.unlocked = false`.

## 2. Что реализовано на стороне LAN Sync (L1–L3, 02.01.2027)

| Компонент                    | Файл                                                         | Назначение                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                                             |
| :--------------------------- | :----------------------------------------------------------- | :--------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Контракт v1.0 и мапперы      | `packages/omnicore_sdk/lib/src/omnicore_contract_v1.dart`    | `OmniCoreContractV1` (pipe, методы, enum-маппинги 3→4 privacy, `AiSlotRequest→VramPriority`), `OmniCoreHostManifestMapper` (LAN Sync манифест → snake_case хоста с `omnicore-mod-lansync`), парсеры `heartbeat/lease/status/crypto fingerprint/panic receipt`, `OmniCoreHostEventMapper` (broadcast/`OmniEvent` ↔ `HostEvent`), `OmniCoreJsonRpcCodec`/`OmniCoreFrameDecoder` (big-endian кадры, 16 МиБ, частичные чтения)                                                                                                                                             |
| JSON-RPC клиент              | `lib/v2/omnicore/omnicore_ipc_client.dart`                   | `OmniCoreIpcClient` поверх абстрактного `OmniCoreIpcTransport`: корреляция по `id` (ответы на неизвестный/повторный id игнорируются), поток `notifications`, таймауты запросов, heartbeat, переподключение при обрыве, `close()`; `OmniCoreLoopbackTransport` для тестов; секреты/тела не логируются                                                                                                                                                                                                                                                                   |
| Windows named pipe транспорт | `lib/v2/omnicore/omnicore_windows_pipe.dart`                 | `OmniCoreWindowsPipeTransport` на `dart:ffi` (`CreateFileW`/`ReadFile`/`WriteFile`/`CloseHandle`): блокирующее чтение в отдельном изоляте, запись `WriteFile`; при отсутствии pipe — понятная `OmniCoreTransportException`                                                                                                                                                                                                                                                                                                                                             |
| Адаптеры хостов              | `lib/v2/omnicore/ipc_hosts.dart`                             | `OmniCoreIpcCoreHost` (`register/unregister/heartbeat/cryptoKeyFingerprint/triggerPanicLock/events/emitEvent`; отсутствующие `core.kv.*`, `core.secret.*`, ключевой материал → `OmniCoreHostUnavailable`), `OmniCoreIpcVramOrchestrator` (`requestLease/releaseLease/availableMb/status/events`; эксклюзивная аренда → честный отказ, доменный `-32003` → `granted=false`), `OmniCoreModeResolver` (`probe()/resolveStartup()`), `OmniCoreAvailability` (диагностика), заглушки недоступных хостов (Power/AI/Telegram/Voice/Clipboard/Pro) с `OmniCoreHostUnavailable` |
| Выбор режима                 | `lib/v2/v2_services.dart`                                    | `OmniCoreModeResolver.resolveStartup()` при старте: probe pipe → `omnicore_host` только если доступны все 8 хостов, иначе полноценный `standalone`; `V2Services.omnicoreAvailability` для диагностики                                                                                                                                                                                                                                                                                                                                                                  |
| Диагностика в UI             | `lib/ui/v2/system_section.dart`                              | Карточка «Интеграция с OmniCore» в разделе «Система»: режим, pipe, доступность, `n/8` хостов, состояние ключа, длительность проверки, причины выбора Standalone (`Key('v2-system-omnicore')`)                                                                                                                                                                                                                                                                                                                                                                          |
| Тесты и фикстуры             | `test/v8_omnicore_*.dart`, `test/fixtures/omnicore_host_v1/` | golden-ответы реального хоста (heartbeat, register, crypto key, VRAM acquire/status, panic receipt, broadcast), контракт/мапперы/кодек, клиент (корреляция, уведомления, ошибки, таймаут, реконнект, обрыв), адаптеры/резолвер, живой интеграционный тест с `OmniCoreHostService` (запускается, если есть бинарь хоста; в CI без OmniCore пропускается)                                                                                                                                                                                                                |

### 2.1 Маппинги

- **crypto_namespace:** `lansync` (манифест LAN Sync) → `omnicore-mod-lansync`
  (требование валидации хоста).
- **PrivacyLevel:** `STRICT_LOCAL → StrictLocal`, `SANITIZED_CLOUD →
PiiRedactedCloud`, `FULL_CLOUD → OpenCloudAllowed`; `AirgappedLocalOnly` не
  назначается по умолчанию (отдельное согласование). `privacy_default` хоста —
  самый строгий уровень среди категорий манифеста LAN Sync; per-category
  политика продолжает действовать на стороне модуля.
- **Приоритеты:** `P0_FOREGROUND → P0Critical`, `P1_INTERACTIVE →
P1Interactive`, `P2_BACKGROUND → P2Background`.
- **Манифест:** `telegram_topics` → `[{topic_tag, description}]`, tool
  `lansync.sync_status` (`READ_ONLY`, `allowed_privacy_tiers: [StrictLocal]`),
  `hot_folders/voice_intents/rpa_macros: []`, `keymap: null`,
  `ai_slot_request {default_priority, max_vram_mb: 512, execution_timeout_sec:
30}`.
- **События:** `module.panic_lock` → `core.panicLock` + `OmniEvent PanicLock`;
  `module.backup_requested`/`module.file_captured` → `core.events.publish`
  (`BackupRequested`/`FileCaptured`); `module.initialized` — хост уже
  публикует `ModuleRegistered` при регистрации; прочие типы →
  `OmniCoreHostUnavailable` (в Contract Freeze v1.0 нет универсального
  `OmniEventKind`).
- **Уведомления хоста:** `core.notify.broadcast` с `alert: PANIC_LOCK` и
  `event: OmniEvent` маппятся в `HostEvent` (`panic_lock`,
  `document_added`, …; неизвестные — `omnicore_event`).

## 3. Что осталось на стороне OmniCore (их план, их репозиторий)

1. `core.kv.*` и `core.secret.*` (scoped namespace модуля) — нужны для
   `CoreHost.readValue/writeValue/deleteValue/readSecret/writeSecret`.
2. Выдача ключевого материала либо host-side AEAD API (`core.crypto.seal/open`)
   — `core.requestCryptoKey` отдаёт только fingerprint, а
   `CoreHost.deriveNamespaceKey` требует ключ.
3. `core.power.*` (capabilities/listSchedules/upsertSchedule/deleteSchedule/
   armWake/cancelWake/setExecutionState/transition/status/runSetup).
4. `core.ai.*` (providers/route/stream), `core.telegram.*`, `core.voice.*`,
   `core.clipboard.*`, `core.pro.*`.
5. События VRAM (`core.vram.*` notify) — сейчас клиент эмитит только
   собственные `lease_granted`/`lease_released`.
6. Persistent MasterDek/unlock (BIP-39 + Argon2id) — хост стартует с
   `MasterDek::generate_random()`.
7. Реальный Dart IPC-клиент/FFI в SDK OmniCore (сейчас `connect()` — mock).

После появления этих методов: включить соответствующие адаптеры в
`lib/v2/omnicore/ipc_hosts.dart`, обновить `_computeHostSupport()` в
`OmniCoreModeResolver` и выполнить L4 (живой E2E, Session 0 служба,
переключение режима в `v2_services.dart`).

## 4. Проверка

```powershell
# Контрактные/клиентские/адаптерные тесты
flutter test --no-pub test/v8_omnicore_contract_test.dart `
  test/v8_omnicore_ipc_client_test.dart test/v8_omnicore_ipc_hosts_test.dart

# Живой интеграционный тест с реальным OmniCoreHostService (Windows):
#   OMNICORE_HOST_EXE=D:\OmniCore\target\debug\omnicore_host_service.exe
#   или бинарь уже лежит по этому пути — тест поднимет его сам на тестовом pipe.
flutter test --no-pub test/v8_omnicore_live_host_test.dart
```

OmniCore-бинарник для локального теста собирается в его репозитории:
`cargo build -p omnicore_host_service` (см. `D:\OmniCore\README.md`).

## 5. Безопасность

- LAN Sync в Standalone не зависит от OmniCore и не требует pipe.
- Отсутствие методов хоста не имитируется: всегда `OmniCoreHostUnavailable`
  с именем метода.
- `core.requestCryptoKey` не отдаёт ключи; адаптер не пытается вывести ключ из
  fingerprint.
- Содержимое JSON-RPC запросов/ответов не логируется; ошибки транспорта
  содержат только имя pipe и код Windows.
- Pipe хоста защищён SDDL (SYSTEM/Administrators/текущий пользователь).
