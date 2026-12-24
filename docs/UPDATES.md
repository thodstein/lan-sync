# Обновления LAN Sync: зеркала, подпись и ротация ключей

## Источники

1. Основной источник — GitHub Releases (`thodstein/lan-sync`), URL
   `https://github.com/thodstein/lan-sync/releases/latest/download/lan-sync-update.json`.
2. При недоступности GitHub манифест и файлы запрашиваются через проверенные
   зеркала (`UpdateService.defaultMirrorPrefixes`): `gh-proxy.com`,
   `xsadwsd.kdns.fr`, `cdn.gh-proxy.org`, `tvv.tw`, `gh-proxy.cc`,
   `gh-proxy.org` (последний — медленный резерв).
3. Последнее успешное зеркало кэшируется в KV `update_last_mirror` и
   используется приоритетно при следующей проверке/загрузке.
4. Пользователь может задать своё HTTPS-зеркало в настройках («Обновления
   приложения» → «Своё зеркало обновлений», KV `update_custom_mirror`);
   принимаются только `https://` URL без пробелов/учётных данных.

Зеркала опрашиваются параллельно после неудачи прямого GitHub (первый валидный
ответ побеждает); при загрузке файла зеркала пробуются последовательно с
докачкой `.part` (HTTP Range) и обязательной проверкой SHA-256.

## Подпись манифеста (Ed25519)

- `lan-sync-update.json` подписывается в release-workflow скриптом
  `tool/sign_update_manifest.dart` ключом из секрета GitHub Actions
  `UPDATE_MANIFEST_PRIVATE_KEY` (base64 32-байтного seed Ed25519).
- В манифест добавляется поле `keyId` (сейчас `v1`) и `signature` (base64
  64 байта). Канонический payload — JSON без `signature` с рекурсивно
  отсортированными ключами (`canonicalUpdateManifestPayload`).
- Приложение проверяет подпись по таблице `updateManifestPublicKeys` в
  `lib/core/updates/update_manifest.dart`. Манифест с зеркала без корректной
  подписи отклоняется. Старые неподписанные манифесты (до v3.3.0) принимаются
  только напрямую с `github.com` по HTTPS.
- После релиза подпись можно проверить вручную:
  ```powershell
  dart tool/verify_update_manifest.dart path\to\lan-sync-update.json
  ```
- В release-workflow есть шаг проверки подписи перед публикацией.

## Ротация ключа

1. Сгенерировать новую пару Ed25519 (seed 32 байта, public 32 байта).
2. Добавить новый публичный ключ в `updateManifestPublicKeys` под новым
   `keyId` (например `v2`), не удаляя старый ключ, пока есть непереобновлённые
   релизы.
3. Заменить секрет `UPDATE_MANIFEST_PRIVATE_KEY` в GitHub Actions и обновить
   `updateManifestKeyId` в `update_manifest.dart` (скрипт подписи возьмёт его
   автоматически; он проверяет совпадение публичного ключа со встроенным).
4. Выпустить релиз, проверить подпись (`verify_update_manifest.dart`) и
   скачивание через зеркало.
5. После того как все поддерживаемые версии перешли на новый ключ, старый
   `keyId` можно удалить из таблицы.

Закрытый ключ хранится только в секретах GitHub и в защищённом офлайн-бэкапе
владельца репозитория; в репозиторий и артефакты он не попадает.
