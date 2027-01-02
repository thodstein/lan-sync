# E2E-чек-лист Windows + Android (v3.4.1 … v3.9.0 / v3.10.0 / v3.11.0 / v4.0.0)

Статусы: ✅ проверено, ⚠️ проверено частично/автотестами, ❌ не проверено
(требуется физическое устройство/ручной сценарий).

## Автоматизация и артефакты

- ✅ `flutter analyze --no-pub` — 0 issues; `dart format`; CI `Analyze & tests`.
- ✅ `flutter test --no-pub --coverage` — полный набор (включая loopback
  транспорта, сопряжение, чат, Vault, обновления, relay, UI-виджеты).
- ✅ v3.6.0: `test/vault_external_import_test.dart` — импорт реальных
  фикстур `.1pux` и `.kdbx` (KDBX4 Argon2d+AES+gzip, неверный пароль,
  повреждение, шифрование в Vault); `test/relay_server_test.dart` —
  нагрузочный сценарий 12 пар × 4 кадра, лимит комнат 503, обрыв
  ожидающего сокета; `test/ui_sections_v36_test.dart` и
  `test/ui_coverage_v36_test.dart` — секции настроек, диагностика, Vault,
  палитра, поиск по настройкам, шаблоны заметок; `test/ci_v36_test.dart` —
  retry Gradle, сканер локализации, гейт покрытия, документация подписи.
- ✅ v3.9.0: backpressure-окно v2 (capability `flow: 1`, ≤16 МиБ в полёте,
  `chunk_ack`, legacy-пиры без окна) — `test/backpressure_v2_test.dart`;
  SFTP known_hosts/ротация — `lib/core/backup/sftp_known_hosts.dart`,
  `test/sftp_known_hosts_test.dart`, UI-тест импорта/ротации в
  `test/backup_targets_ui_test.dart`; докачка `.part` и SHA-256 до rename —
  `test/backup_sftp_test.dart`; парольная авторизация в реальном OpenSSH CI-IT —
  `test/sftp_integration_test.dart` (`LAN_SYNC_SFTP_IT_PASSWORD`); защита
  неподписанных обновлений/откат — `test/update_mirror_v330_test.dart`;
  OSV-SCA и SBOM в CI — `tool/osv_audit.dart`; покрытие/локализация/CI-сборки —
  см. итоги релиза `v3.9.0` в README и `test/ci_v39_test.dart`.
- ✅ v3.9.0: локальный полный прогон (SQLCipher-hooks временно отключены):
  **755 passed, 5 skipped (SQLCipher + 4 SFTP IT), 0 failed**; покрытие
  **70.5% исходный код / 80.5% бизнес-логика / 65.4% сырой lcov**;
  `flutter analyze --no-pub` — 0 issues; `dart tool/l10n_scan.dart` — 0
  замечаний; `dart tool/dependency_audit.dart` — OK; `dart tool/osv_audit.dart`
  — 0 уязвимостей.
- ✅ v3.8.0: SFTP-цели 3-2-1 — `test/backup_sftp_test.dart` (fake-session:
  fingerprint/ключи/PEM, probe, list, temp+rename upload с очисткой, download
  лимиты/симлинки, delete, маппинг ошибок, redaction), сервисные тесты
  CRUD/секретов/слияния/очереди, UI-тест формы/панели,
  `test/sftp_l10n_test.dart`, `test/ci_v38_test.dart`; реальный OpenSSH-сервер —
  `test/sftp_integration_test.dart` в CI-job `sftp-integration` (ubuntu-latest,
  `sshd` + `internal-sftp` на 127.0.0.1:2222): неверный/верный host key, ключ с
  парольной фразой и без, неверные фраза/пароль, полный цикл
  probe→upload→list→download→delete. Локально (Windows, без MSVC) — полный
  набор с временно отключёнными SQLCipher-hooks: **712 passed, 4 skipped (SQLCipher + 3 SFTP IT), 0 failed**; покрытие
  **67.4% исходный код / 78.1% бизнес-логика / 62.6% сырой lcov**; `flutter analyze --no-pub` — 0 issues;
  `dart tool/l10n_scan.dart` — 0 замечаний; `dart tool/dependency_audit.dart` — OK.
- ⚠️ v3.8.0: результаты CI job'ов `sftp-integration`/`android-smoke`/`Windows x64`
  и публикации релиза `v3.8.0` фиксируются после пуша в `main`; ручной E2E на
  физических устройствах (в т.ч. SFTP-бэкап на реальный NAS/OpenSSH с Windows и
  Android) не выполнялся — требуется оборудование/сервер.
- ✅ v3.7.0: локальный полный прогон `flutter test --no-pub --coverage`
  (SQLCipher-hooks временно отключены из-за отсутствия MSVC) — **686 passed,
  1 skipped (SQLCipher), 0 failed**; покрытие: 67.4% исходный код без
  `*.g.dart` (29423/43657), 78.4% бизнес-логика (18771/23940), сырой lcov
  62.5% (31677/50646); CI-гейт `--min 75 --min-overall 63` пройден.
- ✅ v3.7.0: `dart tool/l10n_scan.dart` — 1236 статических строк, 173
  динамических шаблона и 335 полей/шаблонов (0 замечаний), EN/DE/ES на
  паритете; `flutter analyze --no-pub` — 0 issues; `dart tool/dependency_audit.dart`
  — OK.
- ✅ v3.7.0: тесты новых возможностей — `test/vault_import_v2_test.dart`,
  `test/share_links_v2_test.dart`, `test/relay_server_test.dart` (33 standalone),
  `test/sync_resilience_test.dart`, `test/rule_webhook_test.dart`,
  `test/chat_search_export_test.dart`, `test/ui_chat_v2_test.dart`,
  `test/backup_*_test.dart`, `test/backup_targets_ui_test.dart`,
  `test/remote_browser_v2_test.dart`, `test/clipboard_rich_test.dart`,
  `test/ui_clipboard_v2_test.dart`, `test/ui_share_links_v2_test.dart`,
  `test/release_verify_test.dart`, `test/ci_v37_test.dart`,
  `test/l10n_scan_test.dart`; фикстуры keyfile/KDBX и S3/WebDAV fake-серверы.
- ✅ v3.7.0: CI `Build Android & Windows` дополнен job'ами `android-smoke`
  (эмулятор API 36, установка x86_64 APK, запуск MainActivity, uiautomator),
  dry-run Authenticode на self-signed сертификате (`test_windows_signing.ps1`)
  и тихим smoke установщика Inno Setup (`smoke_windows_installer.ps1`);
  release-workflow проверяет 8 ассетов, Ed25519-подпись, хеши, зеркало и
  Range 206 через `tool/verify_release.dart`.
- ⚠️ v3.7.0: результаты CI job'ов `android-smoke`/`Windows x64` и публикации
  релиза `v3.7.0` фиксируются после пуша в `main` и запуска workflow (локально
  нет эмулятора, MSVC, JDK и секретов Windows-сертификата); ручной E2E на
  физических устройствах по-прежнему не выполнялся.
- ✅ v3.6.0: `dart tool/l10n_scan.dart` — 998 статических строк и 154
  динамических шаблона переведены на en/de/es без кириллицы;
  `dart tool/coverage_gate.dart` проверяет ≥60% исходного кода без
  `*.g.dart` и бизнес-логики (значения — в отчёте CI/README v3.6.0).
- ⚠️ v3.6.0: ручной E2E на эмуляторе/физическом Android и установка
  Windows-обновления поверх в этой среде не выполнялись. AVD `lansync36`
  (API 36, 1080×2400) удалось загрузить, но локальная сборка APK не
  завершилась (Gradle 9.9.4 не скачался локально, MSVC/JDK-сборка Windows —
  только в CI); физического устройства и Windows-сертификата нет. Изменения
  v3.6.0 проверены widget/loopback/сервисными тестами и гейтом покрытия.
- ✅ Android release APK v3.4.1 установлен на эмулятор API 36
  (1080×2400, density 420, ~411 dp): первый запуск, PIN, онбординг, дашборд,
  чат; при открытой клавиатуре шапка скрывается, поле ввода и «Отправить»
  видны, сообщение уходит в офлайн-очередь.
- ✅ Релиз v3.4.1: 8 ассетов, Ed25519-подпись манифеста проверена, зеркало
  `gh-proxy.com` отдаёт идентичный манифест, HTTP Range 206.
- ⚠️ Windows x64 v3.4.1: `lan_sync.exe` имеет версию 3.4.1+25; запуск
  распакованного EXE завершился кодом 0 из-за защиты от второго экземпляра
  (на ПК пользователя была запущена установленная v3.3.0). Полный визуальный
  прогон на Windows 10/11 требует обновления установленной версии.

## Проверка на физическом устройстве (02.01.2027, Android 16 / API 36)

Устройство: **CPH2725** (OPPO/OnePlus, serial `ed5d93d4`), Android 16 (SDK 36), подключено по `adb`.
Проверялся релизный APK `v7.0.0` (`lan-sync-android-arm64-v8a.apk`) и APK из CI
(коммит `1af5ce5`, артефакт `lan-sync-android-apk`).

- ✅ Установка `adb install -r` (streamed install): `Success`; `versionName=7.0.0`,
  `versionCode=2036`, `minSdk=29`, `targetSdk=36`.
- ✅ Холодный запуск `MainActivity`: `Status: ok`, `LaunchState: COLD` (2.4–7.7 с,
  первый запуск после установки дольше), `topResumedActivity =
com.lansync.lan_sync/.MainActivity`, процесс жив (`pidof`).
- ✅ Онбординг первого запуска: экран создания PIN (текст про Argon2id-хеш), ввод
  PIN `2468` в оба поля, кнопка «Создать PIN и войти» → мастер настройки.
- ✅ Мастер настройки 5 шагов (язык/тема/акцент → профиль/категории/папка/лимит/
  батарея → сопряжение → резервные копии → «Всё готово» с чек-листом безопасности),
  «Начать пользоваться» → Дашборд.
- ✅ Дашборд: «Защищено», плитки «Файлов в индексе 0», «Устройств 0», «Записей
  Vault 0», «Резервная копия ещё не создавалась», кнопки «Синхронизировать сейчас»/
  «Отправить файлы», нижняя навигация (Дашборд/Категории/Пароли/Чат/Ещё).
- ✅ Блокировка/вход по PIN: «Заблокировать» → экран входа (сообщение «Биометрический
  датчик не найден… используйте PIN-код») → ввод PIN `2468` + Enter → возврат на
  Дашборд.
- ✅ Секция «Ещё»: «Устройства и безопасность», «Журнал», «Мои устройства»,
  «Диагностика и здоровье», «Ссылки для скачивания», «Поиск по настройкам»,
  «Горячие клавиши».
- ✅ Безопасность/доступность: `screencap` экрана онбординга возвращает чёрный кадр
  (`FLAG_SECURE`), после входа UI отображается; `uiautomator dump` содержит пакет
  `com.lansync.lan_sync` и семантические подписи (content-desc) всех элементов.
- ✅ Обновление поверх: APK из CI (run `53218121729`, коммит `1af5ce5`, артефакт
  `lan-sync-android-apk`) установлен `adb install -r` поверх v7.0.0 → `Success`;
  данные/онбординг сохранились (холодный старт показал экран входа по PIN), вход
  PIN `2468` → Дашборд.
- ✅ Нативная библиотека в APK: `app-arm64-v8a-release.apk` содержит
  `lib/arm64-v8a/liblansync_native.so` (575 328 байт; проверено `zipfile`,
  собрано шагом CI `Build native donor library for Android (jniLibs)`).
- ✅ Новая карточка «Интеграция с OmniCore» в V2-хабе (Ещё → … → «V2: AI и
  медиатека» → чип «Система»): «Автономный режим (Standalone)», «OmniCore IPC
  недоступен на этой платформе; режим Standalone», `\\.\pipe\OmniCoreHost_v1`,
  «Хост доступен: Нет», «Хосты OmniCore: 0 / 8», «Хост: core…pro — Нет в IPC
  v1.0», причина «Named pipe OmniCoreHostService доступен только на Windows»;
  рядом — карточка FGS звонка («Не запущена», `camera|microphone`) и OEM-подсказки
  (закрепление в недавних, точные будильники).

## Ручные сценарии

| Сценарий                      | Windows ↔ Android                                                   | Статус                                                                                                  |
| ----------------------------- | ------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| Сопряжение по QR              | Android сканирует QR ПК, `pair_ok`, устройство в списке             | ⚠️ loopback-тесты (`test/pairing_flow_v34_test.dart`), ручной QR на устройствах — нет                   |
| Сопряжение по 6-значному коду | Ввод кода, TOFU-пиннинг ключей                                      | ⚠️ loopback-тесты; реальные устройства — нет                                                            |
| Синхронизация файлов/фото     | Двусторонняя, дельта, gzip, `.part`-докачка, SHA-256                | ⚠️ loopback/интеграционные тесты; реальные устройства — нет                                             |
| Фото-бэкап Android → ПК       | DCIM/Camera/скриншоты, только Wi-Fi/зарядка, дедупликация           | ⚠️ unit/сервисные тесты; реальный Android — нет                                                         |
| Чат: текст/файлы/голосовые    | Очередь офлайн, ответы, реакции, статусы `sent`/`read`, группы      | ⚠️ loopback-тесты и UI-тесты; реальный звонок — нет                                                     |
| Голосовой звонок по LAN       | Приём/отклонение, mute, громкая связь, журнал                       | ⚠️ сервисные тесты и виджет `CallOverlay`; физические устройства — нет                                  |
| Уведомления                   | Зеркалирование Android → ПК, ответ через RemoteInput                | ⚠️ сервисные тесты; разрешение NotificationListener на устройстве — нет                                 |
| Wi-Fi Direct                  | Поиск/передача без роутера                                          | ❌ требуется два физических устройства                                                                  |
| LAN Clipboard                 | Opt-in автоотправка, фильтр секретов, пауза, TTL истории            | ⚠️ unit/loopback-тесты; системный буфер на устройствах — нет                                            |
| Vault                         | Создание, Recovery Key, TOTP, passkeys, заметки, импорт CSV/JSON    | ⚠️ unit/UI-тесты; реальные сервисы — нет                                                                |
| Бэкап 3-2-1 (WebDAV/S3)       | Создание, верификация, восстановление, уведомление об ошибке        | ⚠️ unit-тесты (`backup_scheduler_test.dart`); чистый профиль — нет                                      |
| Бэкап 3-2-1 (SFTP)            | OpenSSH/NAS: probe, upload, list, verify/restore, неверный host key | ⚠️ реальный OpenSSH в CI (`sftp-integration`) + fake-session/UI тесты; ручной Windows↔Android↔NAS — нет |
| Обновление APK поверх         | Скачивание, проверка подписи/сертификата, установка                 | ⚠️ релизный APK установлен через `adb install -r`; in-app установка — нет                               |
| Обновление Windows            | Замена файлов, перезапуск, сохранение данных                        | ⚠️ unit-тесты скрипта/сервиса; ручной прогон на чистом профиле — нет                                    |
| Relay NAT traversal           | `wss://` через relay, E2EE поверх                                   | ⚠️ `test/relay_server_test.dart` и loopback; реальный внешний relay — нет                               |

## Ограничения

- Нет физического Android-устройства и второго ПК в CI, поэтому Wi-Fi Direct,
  реальные голосовые звонки, системные уведомления и обновление in-app
  проверяются автотестами/эмулятором, но не полным ручным E2E.
- Windows-сертификат Authenticode в секретах репозитория не настроен:
  установщик/EXE/MSIX подписываются только при наличии
  `WINDOWS_CERT_PFX_BASE64`/`WINDOWS_CERT_PASSWORD`; пошаговая инструкция —
  `docs/WINDOWS_SIGNING.md`.
- Для ручного прогона на чистом Windows-профиле используйте
  `lan-sync-setup-x64.exe` (per-user установка в `%LOCALAPPDATA%\Programs\LAN Sync`)
  и отдельный тестовый Android-профиль.
- SFTP-бэкап вручную: поднимите OpenSSH/NAS, получите отпечаток
  `ssh-keygen -lf` (или из панели NAS), добавьте цель в «Внешние хранилища»
  (адрес `sftp://host[:port]`, папка относительно домашней, логин, пароль или
  PEM-ключ, отпечаток), проверьте подключение, создайте копию 3-2-1, проверьте
  «Файлы на сервере» → «Проверить»/«Восстановить»; отдельно проверьте отказ при
  неверном отпечатке и при неверной парольной фразе. Парольная авторизация SFTP
  проверяется в CI-IT (верный пароль — полный цикл, неверный — отказ `auth`);
  при ручном E2E дополнительно проверьте импорт `known_hosts` (обычный и
  hashed-формат) и подтверждение ротации отпечатка при смене ключа сервера,
  а также докачку `.part` после обрыва сети.
- v3.9.0: ручной E2E backpressure/обновлений — проверьте на реальной паре
  Windows↔Android передачу большого файла при медленном получателе (паузы окна
  без роста памяти), предупреждение о legacy-манифесте/неподписанном файле
  Windows и откат на предыдущую версию. Физические устройства и
  Windows-сертификат в этой среде недоступны — пункты остаются ручными.
- v3.10.0–v4.0.0: автоматизация — `test/v310_backup_streaming_test.dart`
  (потоковый SFTP 8 МиБ, resume, SHA-mismatch), `v310_incremental_backup_test.dart`
  (полный+2 инкремента, restore всех точек, повреждение цепочки, ретенция,
  ротация, совместимость `.lsyncbackup`), `v310_multidevice_router_test.dart`
  (3+ узла, матрица сетей, fallback, отзыв, офлайн-очередь, реальный loopback
  3 узлов), `v310_cloud_mode_test.dart`/`v310_cloud_token_test.dart` (согласие,
  kill switch, лимиты/квитанции, токены, relay 401/403, недешифруемость relay),
  `v310_media_gallery_test.dart`, `v310_vault_autofill_test.dart` (+ 15 JS-тестов
  расширения), `v310_rules4_test.dart` (17 тестов), `v311_video_call_test.dart`
  (16) и `v311_webrtc_gateway_test.dart` (4) на loopback + fake-медиа,
  `v311_chat3_test.dart` (4) и `v311_group_keys_test.dart` (6),
  `v40_search_test.dart`/`v40_ux_test.dart`/`v40_a11y_test.dart` (онбординг,
  палитра, студия темы, контраст AA, 320dp/textScale 2.0),
  `v310_background_services_test.dart`, `v310_backup_config_export_test.dart`,
  `v40_property_fuzz_test.dart`. Локальный полный прогон и покрытие — в README
  и итоговом отчёте v4.0.0.
- v3.10.0–v4.0.0: ручные сценарии (в среде агента недоступны, требуются
  реальные устройства/сеть/камеры):
  1. Три физических устройства (ПК + 2 Android): сопряжение, роли/метки,
     адресная отправка файла/текста/буфера на два устройства одновременно,
     отзыв одного устройства (второе продолжает работать), офлайн-очередь и
     доставка после возврата сети.
  2. Облако: включение тумблером с согласием, уход из домашнего Wi-Fi в LTE
     (Wi-Fi only блокирует, «мобильные данные разрешены» поднимает relay),
     возврат в LAN без потери сессии, докачка файла после смены сети с
     проверкой SHA-256, лимит трафика/квитанции, kill switch, отказ relay без
     валидного токена (при `--auth-public-key`), просмотр relay-логов без
     открытого текста.
  3. Видеозвонок 1:1 Windows↔Android: входящий/исходящий, разрешения
     камера/микрофон (и отказ), переключение камер/динамика, PiP, таймер,
     история, смена сети/ICE restart, звонок через TURN-хостинг
     (`LAN_SYNC_TURN_*`), освобождение камеры/микрофона после завершения,
     foreground-уведомление Android 14–16.
  4. Chat 3.0: ветка/ответы, редактирование и откат, мягкое удаление,
     голосовая волна, видеосообщение, поиск вложений, группа 3+ участников:
     создание/ротация группового ключа, исключение участника (он не читает
     новые сообщения), обмен конвертами по `chat_group_key_envelope`.
  5. Медиа-галерея на реальных фото/видео/голосовых, сохранение без EXIF;
     браузерное расширение 2.0.0 в Chrome/Edge (логины, TOTP, карта без CVV,
     адрес, passkey assertion на тестовом RP); Vault-мост только loopback.
  6. Правила 4.0: зарядка/геозона/сеть/время, dry-run, лимиты webhook,
     подписанные ревизии и откат; OEM-прошивка (Xiaomi/Huawei/Samsung):
     диагностика «Фон и батарея», разрешение фона/автозапуска, возобновление
     прерванной передачи после убийства процесса.
  7. SFTP 512 МиБ: потоковая загрузка/скачивание без роста памяти, обрыв сети
     и докачка `.part`; инкрементальная цепочка на реальном NAS/внешней цели,
     восстановление на точку и смена парольной фразы.
- v2.0: автоматизация — Rust workspace (`cargo test --workspace`,
  `cargo clippy --workspace --all-targets -- -D warnings`) для BLAKE3/FastCDC/
  zstd, int8-векторов, путей `.sync-tmp`/`.conflict-copy`, питания, Telegram
  crypto/anti-replay/очереди, CV/DBSCAN/NMS, Privacy Gate/AI router, агента и
  7 модулей ПРО; Flutter-тесты `test/v2_*.dart` для Offline-First кэша,
  TieredStorage, превью, Android-коллектора, TLS pinning, OmniCore SDK,
  питания, Telegram-моста, Privacy Gate, AI-роутера, «Спроси галерею»,
  DocRadar/SnapVault, умной очистки, голосового/экранного агента, Screen
  Recall, Meeting Scribe, KVM, Continuity Clipboard, Visual RPA, Trip Guard,
  Self-Updater, UI v2.0 и исправлений v4.0.0 P1/P2; JS-тесты расширения
  запускаются в CI (`node --test ...`). Результаты и покрытие — в отчёте
  релиза и README.
- v2.0: ручные сценарии на целевом оборудовании (недоступны в среде агента):
  1. Windows 10/11 с GPU 6 ГБ VRAM/32 ГБ RAM/NVMe: локальный VLM
     Qwen2.5-VL-7B Q4_K_M без OOM, инференс ≤35 мс/поиск 30k <50 мс,
     DirectML/CUDA и деградация на CPU; 10 ГБ LAN-поток с совпадением BLAKE3.
  2. Android 14–16 (физический): 30 000 превью/таймлайн 60 FPS, кэш ~660 МБ,
     частичные права `READ_MEDIA_VISUAL_USER_SELECTED`, WorkManager ≥15 мин,
     foreground-служба звонка `camera|microphone`, динамическая иконка,
     OEM-фон (Xiaomi/Huawei/Samsung), Keystore/SQLCipher.
  3. Windows Session 0: установка LanSyncPowerService, S4 → RTC wake →
     синхронизация → Hibernate по SMART_SYNC_WITH_CAP, отмена сна при вводе
     за 60 с, BatteryGuard <20%, footprint <10 МБ.
  4. Telegram MTProto: реальный аккаунт/API ID, 5 топиков, файл 2 ГБ в
     закрытый топик, расшифровка на смартфоне с BLAKE3, resume после обрыва,
     отклонение replay/просрочки, FLOOD_WAIT/лимит 30 ГБ/сутки.
  5. AI-провайдеры: реальные ключи Gemini/Groq/OpenRouter/локальные
     Ollama/LM Studio, fallback при 429/сети, Privacy Gate на реальных
     фото/документах, Telegram-бот цикл запрос→ответ без Python.
  6. Голосовой/экранный агент: PTT/wake word, STT <1 с, точный клик через
     UIA+enigo, Kill-Switch, чёрный список окон паролей/банков, удалённое
     управление Android→ПК через iroh/#control.
  7. ПРО: Screen Recall 7–14 дней/Panic Lock, Meeting Scribe 2 канала WASAPI
     Loopback, KVM <150 мс + Privacy Curtain, clipboard-фильтр/затирание 30 с,
     Visual RPA 2 с/0 токенов, Trip Guard/hot folders, Self-Updater Ed25519 +
     атомарная замена Windows/APK.
- v6.0.0: автоматизация — `test/v6_redesign_theme_test.dart`/`v6_redesign_ui_test.dart`
  (токены/темы/контраст AA/навигация/дашборд, 320dp/1280px, reduce motion),
  `v6_donors_service_test.dart` + `v6_v2_ui_donors_test.dart`/`v6_v2_ui_system_test.dart`/
  `v6_v2_ui_models_test.dart` (умные альбомы/инсайты/health/шаблоны/матрица
  доноров, launcher/OEM/FGS через mock-каналы, загрузка моделей по URL,
  l10n en/de/es, 320dp), `v6_cov_*` (core/sync/backup/chat/voice/update/SFTP/
  vector/face, v2 AI/agent/pro/Telegram/MediaStore-контракты, UI vault/
  settings/chat/dashboard/devices/remote browser). Нативный Android
  `MediaV2Bridge.kt`/`MediaV2JobService.kt` компилируется в Android-сборке CI;
  ручной прогон MediaStore на Android 14–16 (частичные права, WorkManager/
  JobScheduler, Keystore) — в списке ниже.
- v6.0.0: ручные сценарии на оборудовании: Android 10–16 — запрос
  `READ_MEDIA_IMAGES/VIDEO/VISUAL_USER_SELECTED`, частичный доступ, импорт
  MediaStore в Offline-галерею, фоновая JobScheduler-задача; переключение
  launcher-иконки classic/teal/dark и возврат; OEM-фон на Xiaomi/Huawei/Samsung;
  визуальный QA редизайна на 320dp–4K, тёмная/светлая тема, textScale 2.0;
  проверка донорских разделов (умные альбомы, шаблоны промптов, health).
- Внешние блокеры v3.10.0–v4.0.0, v2.0 и v6.0.0 (честно): физические устройства/
  камеры/микрофоны и Android 14–16, GPU 6 ГБ VRAM/32 ГБ RAM/NVMe, Windows
  Session 0 admin-сессия, внешний TURN/relay-хостинг и домен/TLS, Windows
  Code Signing сертификат, магазины расширений/реальные сайты для passkeys,
  Telegram API ID/аккаунт, реальные ключи AI-провайдеров, платформенный
  провайдер геозон. Всё, что достижимо в CI/loopback/эмуляторе/тестах,
  автоматизировано; перечисленные ручные сценарии требуют прогона на
  целевом оборудовании, честные ограничения отражены в отчёте и README.
