# Расширение автозаполнения LAN Sync Vault 2.0.0 (Chrome / Edge / Яндекс Браузер)

Локальное расширение Manifest V3 без внешних библиотек и удалённых скриптов.
Оно обращается только к локальному мосту LAN Sync на `127.0.0.1:48731`
(или `localhost`) и заполняет формы логинов, TOTP-коды, карты, адреса и
выполняет WebAuthn-assertion для passkeys, сохранённых в приложении.

## Установка

1. В LAN Sync откройте **Vault → Автозаполнение в браузере**, включите мост и
   скопируйте токен (мост слушает только loopback-интерфейс).
2. В браузере откройте `chrome://extensions`, включите «Режим разработчика» и
   нажмите «Загрузить распакованное расширение», указав папку
   `browser_extension`.
3. Откройте окно расширения, вставьте адрес моста (по умолчанию
   `http://127.0.0.1:48731`) и токен, нажмите «Сохранить» и «Проверить связь».
4. Откройте страницу входа сайта: в поле логина/пароля появится список
   подходящих записей Vault; кнопки заполнения также доступны в окне
   расширения для текущего домена.

Для Firefox: `about:debugging → Этот Firefox → Загрузить временное дополнение →
manifest.json`. В Firefox поддержка `world: "MAIN"` в декларативных content
scripts зависит от версии браузера; перехват WebAuthn-assertion может быть
недоступен, при этом логины, TOTP, карты и адреса работают. Для постоянной
установки требуется `browser_specific_settings`.

## Разрешения и приватность

- `storage` — хранение адреса моста, токена и флага онбординга локально в
  `chrome.storage.local`.
- `activeTab` — определение домена активной вкладки по нажатию на иконку
  расширения.
- `host_permissions` для `http://*/*` и `https://*/*` — внедрение content
  script для заполнения форм на страницах; для `127.0.0.1`/`localhost` —
  запросы к локальному мосту Vault.
- CSP `script-src 'self'; object-src 'none'`; в коде нет динамического
  выполнения кода, вставки HTML-разметки из данных и удалённых скриптов.
- Токен и секреты не логируются и не отправляются никуда, кроме
  `http://127.0.0.1:48731` / `http://localhost:48731` (адрес проверяется).
- Мост проверяет заголовок `Origin`: принимаются только
  `chrome-extension://`, `moz-extension://`, `safari-web-extension://`.
  Content script проверяет, что домен сообщения совпадает с доменом вкладки
  (`sender.url`), а page hook передаёт только собственный `location.origin`.

## Origin binding и API моста (v2)

- `GET /api/ping` — версия API 2 и capabilities (`login`, `totp`, `card`,
  `address`, `passkey`, `notes`).
- `GET /api/entries?domain=&q=` — безопасные метаданные записей: `id`,
  `title`, `username`, `url`, `host`, `category`, `kind`
  (`login`/`card`/`address`/`note`/`passkey`), `hasTotp`, `hasPasskey` и
  маскированные поля карты/адреса. Пароли, TOTP-секреты, CVV и приватные ключи
  passkeys в списке никогда не возвращаются. Без домена логины и passkeys не
  выдаются.
- `GET /api/password?id=&domain=` — пароль только для `login`-записи, чей host
  совпадает с доменом страницы или является его поддоменом (граница метки
  домена). Пустой/некорректный домен, `userinfo` в URL, IDN/не-ASCII и
  Punycode-подмены отклоняются; чужой домен — 403.
- `GET /api/totp?id=&domain=` — текущий TOTP-код (`code`, `remainingSeconds`)
  только для записи с `hasTotp` и совпадающим доменом; секрет не отдаётся.
- `GET /api/card?id=&domain=` — номер/срок/владелец карты из заметки или записи
  Vault по шаблону «Банковская карта»/JSON. CVV по умолчанию не возвращается;
  только при явном `revealCvv=1` (расширение этот параметр не использует и CVV
  не автозаполняет). PIN не отдаётся никогда.
- `GET /api/address?id=&domain=` — ФИО/адрес/телефон/email и другие поля из
  заметки/записи по шаблону «Адрес»/JSON.
- `GET /api/passkeys?rpId=&domain=` — метаданные passkeys для `rpId`
  (`credentialId`, `rpId`, `username`, `publicKey`, `algorithm`, `signCount`);
  `rpId` должен совпадать с доменом или быть его родительским доменом.
- `POST /api/passkey/assertion` — минимальный WebAuthn assertion (ES256):
  `rpIdHash = SHA-256(rpId)`, флаги `UP|UV` (`0x05`), `signCount + 1`,
  `clientDataJSON`, подпись ECDSA P-256 в DER по
  `authenticatorData || SHA-256(clientDataJSON)`. Challenge — не короче 16 байт.
  Приватный ключ расшифровывается только внутри Vault, наружу не передаётся;
  счётчик подписей обновляется в БД.
- Все ответы содержат `Cache-Control: no-store`, `X-Content-Type-Options:
nosniff`, `Referrer-Policy: no-referrer`, `X-Frame-Options: DENY` и CSP
  `default-src 'none'`. Есть лимиты длины query/body, rate-limit запросов и
  неверных токенов (in-memory).

## Passkeys

Расширение перехватывает `navigator.credentials.get` в page-context
(`page_hook.js`, `world: "MAIN"`) только при активном жесте пользователя.
Запрос передаётся через `window.postMessage` в content script, затем в
background и на мост `/api/passkey/assertion`. Если для `rpId` нет passkey в
LAN Sync или мост недоступен, управление возвращается штатному WebAuthn
браузера. Создание новых passkey (`navigator.credentials.create`) расширением
не выполняется — создавайте passkeys в приложении LAN Sync (Vault → Passkeys);
в окне расширения показываются сохранённые passkeys для текущего домена и
кнопка копирования `credentialId`.

## Ограничения

- Токен хранится в `chrome.storage.local`; используйте отдельный профиль
  браузера и не устанавливайте расширение на чужом компьютере.
- Автозаполнение не выполняет отправку формы и не обходит CAPTCHA/двухфакторную
  защиту; для TOTP нужно поле с `autocomplete="one-time-code"` или подходящей
  подписью.
- CVV карты намеренно не автозаполняется; вводите его вручную.
- Определение полей форм эвристическое (autocomplete/name/id/placeholder/
  label); нестандартные формы могут требовать ручного выбора.
- Расширение ориентировано на Chromium (Chrome/Edge/Яндекс Браузер); в Firefox
  перехват WebAuthn через MAIN world может отличаться.
