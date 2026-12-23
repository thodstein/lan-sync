---
name: LAN Sync Security Review
description: Audit and harden LAN Sync security and reliability: E2EE, RPC path validation, Vault/passkeys/notes, SQLCipher, backups 3-2-1, updates, tokens, crash/HIBP opt-in
---

# Безопасность и надёжность LAN Sync

Используй при аудите безопасности, изменении криптографии/транспорта/Vault/обновлений/бэкапов и перед крупными релизами. Связанный навык — `lan-sync-dev`.

## Модель угроз и инварианты

1. **E2EE.** `SecureConnection` (`lib/network/transport/secure_connection.dart`): Ed25519-идентификация + X25519 эфемерный обмен + AES-256-GCM на каждый кадр, TOFU-проверка публичного ключа из `PairedDevices`. Не ослаблять проверку подписи/TOFU, не добавлять передачу открытых данных вне E2EE. Relay (`relay_tunnel_service.dart`) — только транспорт шифрованных кадров.
2. **Файлы и пути.** Любой путь из RPC/манифеста проходит `PathSanitizer` (`splitRelativeSegments`, `sanitizeRelativePath`, `sanitizeFileName`, `joinAbsolute`) и проверку корня. Запрещены `..`, абсолютные пути, выход за корень; `remote_*` RPC проверяют `_normalizeRemoteFolder`/`_findRemoteRow` и работают только с индексом.
3. **Целостность.** SHA-256 проверяется в `FileTransferReceiver`/`FilePushReceiver` (включая дельту и gzip), в `UpdateService.downloadLatest` (сверка с манифестом), при восстановлении `.lsyncvault` и бэкапов. Не обходить финальную проверку при докачке `.part`.
4. **Секреты.** Только `SecretStore` (`flutter_secure_storage`): PIN-хеш, мастер-ключ Vault, recovery wrap, ключ SQLCipher (`DbEncryptionManager.loadOrCreateKey`). Токены веб-доступа и Vault-моста — случайные (`Random.secure`), не логируются, ответы моста с `Cache-Control: no-store`. Пароли/ключи не попадают в журналы и crash-отчёты.
5. **Vault 3.0.** Пароли, TOTP-секреты, приватные ключи passkey (ECDSA P-256), содержимое заметок и вложений шифруются AES-256-GCM с уникальным AAD. Шаринг записей — PBKDF2-HMAC-SHA256 (100k) + AES-256-GCM, парольная фраза ≥ 8 символов. HIBP — только k-anonymity (5 символов SHA-1), фоновый мониторинг opt-in.
6. **SQLCipher.** Ключ 256 бит из защищённого хранилища; миграция существующей открытой БД через `sqlcipher_export`, проверка зашифрованной копии ключом до замены, безопасное удаление временной открытой копии (`_secureDelete`), восстановление после аварийной миграции. Если SQLCipher недоступен — статус `encrypted=false` и предупреждение в аудите, не молчаливая потеря данных.
7. **Бэкапы 3-2-1.** Экспорт таблиц в gzip-JSON, шифрование PBKDF2 + AES-256-GCM (AAD `lansync-backup-v1`), копии в основное/второе/внешнее хранилище с дедупликацией путей и ротацией, восстановление только с верной фразой.
8. **Обновления.** Манифест и ассеты только из GitHub Releases; SHA-256 обязателен; stable-канал не ставит пре-релизы; beta-канал — только не-draft релизы с манифестом; откат на предыдущую версию через тег `v<previous>`; Windows-установщик проверяет `robocopy` exit code < 8. Дополнительно `UpdateService.installDownloaded` проверяет подпись: APK — совпадение сертификата с установленным приложением (`MainActivity.verifyApkSignature`), Windows — Authenticode (`NativeBridge.checkWindowsSignature`, недействительная подпись отклоняется). В CI — `apksigner verify`, SBOM CycloneDX 1.5 (`tool/generate_sbom.dart`) и аудит lockfile (`tool/dependency_audit.dart`).
9. **Внешние действия и веб-кабинет.** `lansync://`, Android-плитки/App Shortcuts/виджет и кнопки уведомлений разбираются строгим белым списком (`lib/core/utils/deep_link.dart`), лимит длины/текста 4096, без побочных эффектов при разборе. Веб-кабинет: QR-вход через одноразовую ссылку → HttpOnly/SameSite=Strict cookie, CSP, security-заголовки, опциональный HTTPS (самоподписанный EC P-256, HSTS, откат на HTTP при ошибке; см. `docs/TLS.md`). Быстрая отправка без сопряжения: PBKDF2 120k + AES-256-GCM, rate-limit, TTL, обнуление ключей. Модель угроз — `docs/THREAT_MODEL.md`, fuzz-тесты — `test/fuzz_security_test.dart`.
10. **Opt-in.** Crash-отчёты пишутся только при `KvKeys.crashReportingEnabled=true` и никуда не отправляются автоматически. Экспорт отчёта — вручную в буфер обмена.
11. **Аудит.** `SecurityAuditService` оценивает 0–100: шифрование БД, PIN/биометрия/таймаут, Vault/recovery/слабые/повторные/утекшие пароли, бэкапы, сеть, веб-доступ/relay, обновления, сопряжения. Самовосстановление (`SelfHealingService`) проверяет `PRAGMA integrity_check`, сверяет индекс с диском, удаляет осиротевшие вложения и устаревшие `.part`.

## Чек-лист аудита кода

- [ ] Новые RPC-методы зарегистрированы в `_attachConnection`, валидируют входные параметры и пути, не логируют секреты.
- [ ] Новые сетевые/файловые операции проверяют SHA-256 и не выходят за корень.
- [ ] Новые секреты/токены — через `Random.secure`/`SecretStore`, без вывода в лог/UI без явного запроса.
- [ ] Новые шифрованные поля используют AES-256-GCM с AAD и не хранятся в открытом виде.
- [ ] Новые фоновые проверки — opt-in/не чаще заданного интервала, с обработкой отсутствия сети.
- [ ] Android-разрешения минимально необходимы; exported-компоненты защищены permission/intent-filter.
- [ ] Тесты на негативные сценарии (неверная фраза, path traversal, подмена SHA-256, истёкший токен/гостевая сессия) присутствуют.
- [ ] `flutter analyze --no-pub` — 0 issues; CI зелёный.
