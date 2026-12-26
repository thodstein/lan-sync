# План развития LAN Sync (v3.3.x → v3.7.0)

Составлен 25.12.2026 по итогам аудита v3.3.0. Выполнен в режиме `/max`;
статусы и фактические результаты отражены в README (разделы v3.4.0, v3.4.1,
v3.5.0, v3.6.0, v3.7.0) и в `docs/THREAT_MODEL.md`, `docs/E2E_CHECKLIST.md`,
`docs/DEV_SETUP.md`, `docs/WINDOWS_SIGNING.md`, `docs/BACKUP.md`.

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
  бизнес-логика ≥75%) — выполнено в v3.7.0 (фактически 67.4% и 78.4%).
- Изменения в `origin/main`, авто-релиз v3.7.0 создан, 8 ассетов, подписанный
  манифест, проверены зеркала и Windows-установщик.
- `git status --short` пуст; отчёт по каждому пункту, проверкам и ограничениям.
