# Карта возможностей LAN Sync

| Возможность | Основные файлы | UI / команды |
| --- | --- | --- |
| E2EE-транспорт, рукопожатие, RPC | `lib/network/transport/secure_connection.dart`, `protocol.dart`, `transport_server.dart`, `transport_client.dart`, `peer_lookup.dart` | — |
| Чанковая передача, докачка, дельта, gzip, профили | `lib/network/transport/file_transfer.dart`, `transfer_tuning.dart`, `rate_limiter.dart` | `ui/dashboard/transfer_center_dialog.dart` |
| Движок синхронизации, манифесты, конфликты, корзина, параллельные потоки | `lib/sync/engine/sync_engine.dart` | `ui/dashboard/dashboard_screen.dart`, `ui/settings/trash_dialog.dart` |
| Rules Engine 2.0 | `lib/core/rules/rules_engine.dart` + `_prepareSyncCycle`/`_runSync` в движке | `ui/settings/automation_rules_section.dart` |
| Сканер, Ignore, классификация | `lib/sync/scanner/file_scanner.dart`, `core/utils/path_sanitizer.dart` | `ui/settings/categories_screen.dart` |
| mDNS/Wi-Fi Direct/доверенные сети/диагностика | `lib/network/discovery/*`, `network/diagnostics/network_diagnostics_service.dart` | настройки → диагностика |
| Сопряжение QR/код | `lib/network/pairing/pairing_service.dart` | `ui/settings/devices_security_screen.dart` |
| Vault (пароли, TOTP, passkeys, заметки, шаринг, HIBP) | `lib/vault/passwords/password_vault_service.dart`, `vault/passwords/totp.dart` | `ui/vault_ui/passwords_contacts_screen.dart`, `vault_extras_tabs.dart` |
| Автозаполнение в браузере | `lib/vault/vault_bridge_service.dart`, `browser_extension/*` | `VaultBridgeDialog` в `vault_extras_tabs.dart` |
| Контакты и vCard | `lib/vault/contacts/contacts_sync_service.dart` | вкладка «Контакты» Vault |
| LAN-чат 2.0 (ответы, реакции, голос, группы, статусы) | `lib/sync/chat/lan_chat_service.dart` | `ui/chat/chat_screen.dart` |
| Уведомления Android ↔ ПК, ответ с ПК | `lib/sync/notifications/notification_mirror_service.dart`, `android/.../LanNotificationListenerService.kt`, `MainActivity.kt` | `chat_screen.dart` → «История уведомлений» |
| Буфер обмена | `lib/sync/clipboard/lan_clipboard_service.dart` | дашборд, плитка Android |
| Удалённый проводник 2.0 | RPC `remote_list/mkdir/rename/delete/upload_*` в движке | `ui/dashboard/remote_browser_dialog.dart` |
| Веб-доступ и гостевой приём | `lib/network/web/web_access_service.dart` | настройки → «Веб-доступ и гостевой приём» |
| Relay (NAT traversal) | `lib/network/relay/relay_tunnel_service.dart`, `tool/relay_server.dart` | `RelayAccessSection` в `reliability_sections.dart` |
| Машина времени (.lansync_trash) | `_moveToTrash`, `listTrashItems`, `restoreTrashItem`, `cleanupTrash` в движке | `ui/settings/trash_dialog.dart` |
| SQLCipher, аудит, бэкапы 3-2-1, самовосстановление, crash-отчёты, beta/откат | `core/database/db_encryption.dart`, `core/security/security_audit_service.dart`, `core/backup/backup_service.dart`, `core/health/self_healing_service.dart`, `core/diagnostics/crash_reporting_service.dart`, `core/updates/update_service.dart` | `ReliabilitySection` в `reliability_sections.dart`, `ui/settings/update_section.dart` |
| Настройки и авторизация | `core/auth/auth_service.dart`, `core/crypto/crypto_service.dart`, `ui/settings/devices_security_screen.dart` | экран «Устройства и безопасность» |
| Фоновая работа/трей/Share/Quick Tile/виджет | `sync/background/*`, `android/.../MainActivity.kt`, `LanQuickTileService.kt`, `LanSyncWidgetProvider.kt`, `windows/runner/*` | — |
| Обновления | `core/updates/update_service.dart`, `.github/workflows/release.yml`, `installer/lan_sync.iss`, `scripts/build_msix.ps1` | `ui/settings/update_section.dart` |
| Тесты | `test/v2_features_test.dart` (основной v2), `test/integration_test.dart`, `test/pure_logic_test.dart`, `test/crypto_service_test.dart`, `test/update_service_test.dart`, `test/widget_test.dart` | GitHub Actions `build.yml` |
