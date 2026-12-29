# Relay-сервер LAN Sync (удалённый доступ вне LAN)

`tool/relay_server.dart` — автономный WebSocket-relay (Relay 2.0), который сводит два
устройства в комнату `sorted(self, peer)` и прозрачно передаёт кадры E2EE.
Relay **не хранит и не расшифровывает** данные: рукопожатие X25519 + Ed25519
и AES-256-GCM выполняются на устройствах LAN Sync.

Сервер не использует внешних Dart-пакетов (только `dart:*`), поэтому собирается
и как `dart run tool/relay_server.dart`, и как standalone exe в Docker без
Flutter SDK.

## Запуск локально

```powershell
dart run tool/relay_server.dart --port 8787
```

Подключение в приложении: «Устройства и безопасность» → «Удалённый доступ через
relay»: укажите `wss://ваш-домен/ws` (или `ws://127.0.0.1:8787/ws` для
локальной проверки) и включите relay на обоих устройствах.

## Docker

```bash
docker build -f deploy/relay/Dockerfile -t lan-sync-relay .
docker run -d --name lan-sync-relay -p 8787:8787 --restart unless-stopped lan-sync-relay
```

Образ собирается на закреплённом `dart:3.14.5` (Debian 13 trixie), а runtime
основан на `debian:trixie-slim` — том же Debian release/glibc. Дополнительно
из build-стадии копируется `/runtime/` (официальный паттерн Dart AOT для
`dart compile exe`), поэтому AOT-бинарник не зависит от несовпадения glibc
между стадиями. В образе непривилегированный пользователь `relay`, заданы
дефолтные `ENV` `RELAY_*`, `STOPSIGNAL SIGTERM`, `EXPOSE 8787` и `HEALTHCHECK`
на `/readyz` (`curl -fsS http://127.0.0.1:${RELAY_PORT:-8787}/readyz`).
Параметры можно переопределить через `-e RELAY_...=...` или аргументы в конце
команды `docker run` (CLI имеет приоритет над env).

В продакшене обязательно publish за TLS-терминатором (nginx, Caddy, Traefik)
и используйте `wss://`: relay пропускает только WebSocket-апгрейд на `/ws` с
параметрами `self` и `peer`.

Пример Caddy (`Caddyfile`):

```text
relay.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Пример nginx:

```nginx
server {
    listen 443 ssl http2;
    server_name relay.example.com;
    # ssl_certificate ...;
    location /ws {
        proxy_pass http://127.0.0.1:8787;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        # ВАЖНО: перезаписываем X-Forwarded-For, а не добавляем клиентский
        # ($proxy_add_x_forwarded_for / $http_x_forwarded_for небезопасны).
        proxy_set_header X-Forwarded-For $remote_addr;
        proxy_send_timeout 3600s;
        proxy_read_timeout 3600s;
    }
}
```

> `trustProxyHeaders=true` безопасен только если relay недоступен напрямую и
> стоит за доверенным reverse-proxy, который **перезаписывает**
> `X-Forwarded-For: $remote_addr`. Не используйте
> `$proxy_add_x_forwarded_for` и не пробрасывайте клиентский заголовок: иначе
> клиент подделает IP и обойдёт per-IP лимиты. Даже при
> `trustProxyHeaders=true` relay проверяет первый непустой адрес из
> `X-Forwarded-For` через `InternetAddress.tryParse`: некорректное значение
> игнорируется, и учитывается реальный peer (`connectionInfo.remoteAddress`).
> При `trustProxyHeaders=false` заголовок и вся цепочка полностью игнорируются.

## Конфигурация: env и CLI

Приоритет: **CLI > env > дефолты**. Чистая функция
`parseRelayConfig({environment, args})` возвращает `RelayConfigResult`
(`config` / `error` / `showHelp`) и используется в тестах. При ошибке в
`main` сообщение печатается в `stderr`, процесс завершается с кодом **2**;
`--help` печатает справку и завершается с кодом 0.

| Параметр              | Env                              | CLI                                                   | Дефолт              | Описание                                                                                       |
| --------------------- | -------------------------------- | ----------------------------------------------------- | ------------------- | ---------------------------------------------------------------------------------------------- |
| `host`                | `RELAY_HOST`                     | `--host <addr>`                                       | `0.0.0.0`           | Адрес прослушивания                                                                            |
| `port`                | `RELAY_PORT`                     | `--port <port>`                                       | `8787`              | TCP-порт (`0` — эфемерный, для тестов)                                                         |
| `maxRooms`            | `RELAY_MAX_ROOMS`                | `--max-rooms <n>`                                     | `4096`              | Максимум ожидающих комнат                                                                      |
| `maxFrameBytes`       | `RELAY_MAX_FRAME_BYTES`          | `--max-frame-bytes <n>`                               | `16777216` (16 МиБ) | Максимальный payload одного WebSocket-сообщения; больше — close `1009`                         |
| `maxEndpointIdLength` | `RELAY_MAX_ENDPOINT_ID_LENGTH`   | `--max-endpoint-id-length <n>`                        | `128`               | Максимальная длина `self`/`peer`                                                               |
| `roomIdleTtl`         | `RELAY_ROOM_IDLE_TTL`            | `--room-idle-ttl <dur>`                               | `5m`                | TTL бездействия ожидающей комнаты                                                              |
| `sweepInterval`       | `RELAY_SWEEP_INTERVAL`           | `--sweep-interval <dur>`                              | `30s`               | Интервал фоновой очистки комнат                                                                |
| `maxConnectionsPerIp` | `RELAY_MAX_CONNECTIONS_PER_IP`   | `--max-connections-per-ip <n>` (алиас `--max-per-ip`) | `64`                | Одновременных соединений с одного IP                                                           |
| `maxRoomsPerIp`       | `RELAY_MAX_ROOMS_PER_IP`         | `--max-rooms-per-ip <n>`                              | `64`                | Одновременных ожидающих комнат с одного IP                                                     |
| `maxConnectionsTotal` | `RELAY_MAX_CONNECTIONS_TOTAL`    | `--max-connections-total <n>`                         | `10000`             | Общий максимум одновременных соединений                                                        |
| `maxBufferedBytes`    | `RELAY_MAX_BUFFERED_BYTES`       | `--max-buffered-bytes <n>`                            | `4194304` (4 МиБ)   | Порог исходящей очереди пира для backpressure                                                  |
| `shutdownGracePeriod` | `RELAY_SHUTDOWN_GRACE_PERIOD`    | `--shutdown-grace <duration>`                         | `5s`                | Таймаут graceful shutdown                                                                      |
| `pingInterval`        | `RELAY_PING_INTERVAL`            | `--ping-interval <duration>`                          | `30s`               | WebSocket ping; `0` отключает                                                                  |
| `partialFrameTimeout` | `RELAY_PARTIAL_FRAME_TIMEOUT`    | `--partial-frame-timeout <dur>`                       | `30s`               | Дедлайн сборки одного частичного кадра; истёк — close `1008` frame timeout                     |
| `trustProxyHeaders`   | `RELAY_TRUST_PROXY_HEADERS`      | `--trust-proxy-headers[=bool]`                        | `false`             | Брать IP из первого `X-Forwarded-For` (только за доверенным прокси!)                           |
| `authPublicKey`       | `LAN_SYNC_RELAY_AUTH_PUBLIC_KEY` | `--auth-public-key <base64>`                          | не задан            | Требовать подписанный `CloudAccessToken` на `/ws` (Ed25519, можно список ключей через запятую) |

Длительности (`<dur>`) принимаются в секундах без суффикса или с суффиксом
`ms`/`s`/`m`/`h` (например `30s`, `5m`, `500ms`), максимум — **365 дней**
(`8760h`); переполнение/`Infinity`/отрицательные/слишком большие значения дают
ошибку конфигурации (exit 2), без `assert`-зависимости в AOT. Булевы значения
env: `1/true/yes/on` и `0/false/no/off`. `parseRelayConfig` и конструктор
`RelayServer` валидируют диапазоны: порт `0..65535`, `maxFrameBytes` —
`1..256 МиБ`, `maxBufferedBytes` — `1..1 ГиБ`, лимиты комнат/соединений —
`1..1000000`, `maxEndpointIdLength` — `1..4096`, `roomIdleTtl`/`sweepInterval`/
`partialFrameTimeout` > 0, `shutdownGracePeriod`/`pingInterval` >= 0.

## Служебные эндпоинты

HTTP keep-alive/простаивающие соединения ограничены `HttpServer.idleTimeout`
(30s); на уже отсоединённые WebSocket-сокеты он не влияет (там работают ping и
`partialFrameTimeout`). Healthcheck `curl` успевает за 3s и не затрагивается.

- `GET /health` — JSON-сводка (liveness, `200` всегда, пока HTTP-сервер
  доступен; при draining тоже `200`). Поля:
  `status` (`ok` / `draining` / `not_ready`), `ready`, `draining`,
  `uptimeSeconds`, `rooms`, `waitingEndpoints`, `activeConnections`,
  `activeSockets`, `activePairs`, `connectionsTotal`, `framesForwarded`,
  `bytesForwarded`, `roomsExpiredTotal`, `backpressureClosedTotal`,
  `frameTimeoutsTotal`, `reservedConnections`, `maxFrameBytes`, `maxRooms`,
  `maxEndpointIdLength`, `maxConnectionsPerIp`, `maxRoomsPerIp`,
  `maxConnectionsTotal`, `maxBufferedBytes`, `roomIdleTtlSeconds`,
  `sweepIntervalSeconds`, `shutdownGraceSeconds`, `partialFrameTimeoutMs`,
  `trustProxyHeaders`, `authRequired`, `authFailuresTotal`. Не раскрывает ID
  устройств и содержимое кадров.
- `GET /readyz` — readiness-проба для Docker/балансировщика:
  - `200 {"status":"ready"}` — сервер запущен и не в draining;
  - `503 {"status":"draining"}` — идёт плавная остановка;
  - `503 {"status":"not_ready"}` — сервер ещё не запущен или уже остановлен
    (после `stop()`/`beginShutdown()` HTTP-сервер закрывается; состояние
    `ready=false`, `draining=false`, `status="not_ready"`).
- `GET /metrics` — метрики Prometheus:
  - `lansync_relay_rooms`, `lansync_relay_waiting_endpoints`;
  - `lansync_relay_active_connections`, `lansync_relay_active_sockets`,
    `lansync_relay_active_pairs`;
  - `lansync_relay_connections_total`, `lansync_relay_frames_forwarded_total`,
    `lansync_relay_bytes_forwarded_total`;
  - `lansync_relay_uptime_seconds`;
  - `lansync_relay_ready` (1/0), `lansync_relay_draining` (1/0);
  - `lansync_relay_rooms_expired_total` — комнаты, закрытые по idle TTL;
  - `lansync_relay_backpressure_closed_total` — пары, закрытые из-за
    медленного потребителя;
  - `lansync_relay_frame_timeouts_total` — частичные кадры, закрытые по
    `partialFrameTimeout`;
  - `lansync_relay_rejected_total{reason="..."}` — отказы/события по причинам:
    `not_found`, `upgrade_required`, `invalid_peer`, `invalid_id`,
    `too_many_rooms`, `too_many_connections`, `ip_connection_limit`,
    `ip_room_limit`, `draining`, `frame_too_large`, `frame_timeout`,
    `slow_consumer`, `upgrade_failed`, `auth_failed`;
  - `lansync_relay_auth_required` (1/0) и
    `lansync_relay_auth_failures_total{reason="..."}` — отказы проверки токена
    (`missing`, `malformed`, `bad_signature`, `expired`, `not_yet_valid`,
    `room_mismatch`, `device_mismatch`).

## Валидация, лимиты и коды ответов

- Query-строка `/ws?self=...&peer=...` разбирается безопасно: некорректный
  percent-encoding/UTF-8 (например `self=%FF`) не роняет процесс и даёт `400`
  (`invalid_peer`).
- `self`/`peer` — 1–`maxEndpointIdLength` (128) символов `[A-Za-z0-9._:-]`,
  должны отличаться; иначе `400` (`invalid_peer` / `invalid_id`).
- WebSocket upgrade проверяется по list-based заголовкам без
  `HttpHeaders.value`/`WebSocketTransformer.isUpgradeRequest` (они бросают
  `HttpException` на дублях): дублирующиеся/пустые/некорректные
  `Connection`/`Upgrade`/`Sec-WebSocket-Key`/`Sec-WebSocket-Version` → `400`
  (`upgrade_failed`); обычный HTTP GET на `/ws` без апгрейда → `400`
  (`upgrade_required`); неизвестный путь → `404` (`not_found`). В `101`
  ответе не отправляются `Content-Length` и `Transfer-Encoding`. Любые
  необработанные исключения обработчика перехватываются error boundary
  (`400`/`500`), процесс не падает.
- Лимиты проверяются **до WebSocket upgrade** (HTTP-ответ до 101), причём
  слоты соединения **и** комнаты резервируются до `await` апгрейда, поэтому
  одновременные подключения не превышают лимиты:
  - общий лимит соединений `maxConnectionsTotal` → `503`
    (`too_many_connections`);
  - лимит соединений с IP `maxConnectionsPerIp` → `429`
    (`ip_connection_limit`);
  - лимит ожидающих комнат `maxRooms` → `503` (`too_many_rooms`);
  - лимит ожидающих комнат с IP `maxRoomsPerIp` → `429` (`ip_room_limit`);
  - новые `/ws` во время draining → `503` (`draining`).
  - При ошибке upgrade слоты освобождаются (`upgrade_failed`); при остановке
    во время in-flight upgrade используется эпоха резерваций, поэтому
    `reservedConnections`/`reservedRooms` не уходят в минус. Счётчики
    соединений/комнат/IP освобождаются при закрытии сокета или комнаты (в т.ч.
    при замене устройства `4000 replaced`, pairing, idle TTL и shutdown).
- IP клиента берётся из `HttpRequest.connectionInfo`; при
  `trustProxyHeaders=true` — первый непустой адрес из `X-Forwarded-For`,
  проверенный как IP (`InternetAddress.tryParse`). Некорректный заголовок
  игнорируется (fallback на реальный peer); без `trustProxyHeaders` цепочка
  не используется вообще.
- Кадр/сообщение больше `maxFrameBytes` (16 МиБ) — `rejected_total{reason="frame_too_large"}`
  и закрытие кодом `1009` (`frame too large`). Проверка действует и для
  ожидающего сокета (до появления партнёра), и для установленной пары (в этом
  случае закрываются оба сокета пары). Длины проверяются до любой арифметики и
  аллокации: 64-битные `payloadLength` с установленным старшим битом, огромные
  continuation-длины и `base + payloadLength` обрабатываются без переполнения
  `int`/OOM и дают `1009`; размеры control-кадров с length-code `126`/`127`
  (даже если декодированная длина ≤ 125) → `1002`.
- RFC-проверки: клиентские кадры обязаны быть masked (`1002`); неизвестный
  opcode/RSV/неожиданный continuation → `1002`; невалидный UTF-8 в text или
  close-reason → `1007`; close-код на проводе валидируется (нельзя `1005`/
  `1006`/`1015`/`<1000`/`>=5000` и зарезервированные `1004`/`1016..2999` —
  `1002`), close payload длины 1 → `1002`; валидный close-handshake
  возвращается эхом (пустой close — пустым), reason при обрезке до 123 байт
  режется по границе UTF-8; fragmentation с interleaved ping/pong
  поддерживается.
- Ожидающий сокет, который бездействует дольше `roomIdleTtl` (по
  `lastActivityAt`), закрывается кодом `4001` (`idle timeout`), комната и
  счётчики освобождаются, `rooms_expired_total` увеличивается. Активные пары
  по этому TTL не закрываются. Любой входящий chunk от ожидающего сокета
  (завершённое data-сообщение, control ping/pong, а также частичный кадр)
  обновляет `lastActivityAt`; до pairing данные не пересылаются.
- Сборка частичного WebSocket-кадра (заголовок/продолжение) ограничена
  `partialFrameTimeout` (30s) для waiting и paired: по истечении дедлайна
  сокет(ы) закрываются `1008` (`frame timeout`), увеличиваются
  `frame_timeouts_total` и `rejected_total{reason="frame_timeout"}`. Таймер
  сбрасывается после завершения кадра, поэтому «вечно висящий» полукадр не
  держит память.
- Замена уже ожидающего устройства с тем же `self` в комнате закрывает старое
  соединение кодом `4000` (`replaced`).

## Backpressure и буферы

Серверный WebSocket реализован поверх detached TCP-сокета с ограниченной
исходящей очередью и `Socket.flush()`: если получатель не читает, TCP-буфер
заполняется, flush блокируется, очередь кадров растёт, а `bufferedAmount`
отражает реальный объём неотданных байт. Перед пересылкой в целевой сокет
проверяется `target.bufferedAmount > maxBufferedBytes` (по умолчанию **4 МиБ**):

- пара закрывается кодом `1013` (`slow consumer`) для обоих сокетов,
  исходящие очереди сбрасываются (память не растёт неограниченно);
- `lansync_relay_backpressure_closed_total` и
  `lansync_relay_rejected_total{reason="slow_consumer"}` увеличиваются;
- счётчики пары/соединений освобождаются после закрытия сокетов.
- Входящий буфер ограничен `maxFrameBytes` на соединение: длина проверяется до
  аллокации, рост буфера — геометрический с запасом ~12.5% (без удвоения под
  большой кадр), а незавершённый кадр дополнительно ограничен по времени
  `partialFrameTimeout`.
- Для контроля «мёртвых» соединений используется `pingInterval` (30s):
  пинг отправляется раз в интервал; при отсутствии pong в течение следующего
  интервала соединение закрывается кодом `1001` (`ping timeout`).

## Graceful shutdown и перезапуск

`Future<void> beginShutdown({Duration? grace})` идемпотентна (повторные
вызовы возвращают тот же future):

1. `draining=true`, `/readyz` отвечает `503 draining`, новые `/ws` (до upgrade) —
   `503` (`rejected_total{reason="draining"}`); HTTP-сервер остаётся доступен
   для `/health`, `/readyz`, `/metrics` на время ожидания.
2. Отменяется таймер sweep.
3. Ожидающие сокеты и все пары закрываются кодом `1001`
   (`server shutting down`); комнаты/пары очищаются.
4. Ожидание завершения закрытия соединений до `grace` (по умолчанию
   `shutdownGracePeriod`, 5s); по истечении — принудительное уничтожение
   оставшихся сокетов.
5. Счётчики активных соединений/сокетов/пар/комнат и резерваций обнуляются,
   эпоха резерваций увеличивается (запоздавший in-flight upgrade получит
   close `1001`/`draining` и не попадёт в остановленный сервер), `_startedAt=null`,
   `_draining=false`, `_stopping=false`, HTTP-сервер закрывается (`force: true`).
   Состояние становится `ready=false`, `draining=false`, `/health` →
   `status="not_ready"`.

`stop()` оставлен совместимым: это жёсткая остановка `beginShutdown(grace:
Duration.zero)`. После остановки тот же экземпляр `RelayServer` можно снова
запустить через `start()` (перепривязка порта, состояние `ready`, `/readyz`
снова `200`). В `main()` SIGINT (и SIGTERM на POSIX; на Windows безопасно
игнорируется) запускает `beginShutdown()` и затем `exit(0)`; повторный сигнал
завершает процесс немедленно. `Dockerfile` использует `STOPSIGNAL SIGTERM`.

## Логи

Relay пишет только обезличенные события: запуск (`ws://host:port/ws`), факт
ожидания партнёра, факт установки пары, число истёкших комнат, тип ошибки
обработки запроса. **Device ID, `self`/`peer`, `roomKey`, содержимое кадров и
токены в логи не попадают.**

## Пример Caddy/nginx с healthcheck

Пример Caddy с автоматическим TLS (Let's Encrypt) и healthcheck:

```text
relay.example.com {
    reverse_proxy 127.0.0.1:8787
    header {
        Strict-Transport-Security "max-age=31536000; includeSubDomains"
        X-Content-Type-Options "nosniff"
    }
}
```

Nginx healthcheck (для Kubernetes/балансировщика используйте `/readyz`):

```nginx
location = /readyz {
    proxy_pass http://127.0.0.1:8787/readyz;
    access_log off;
}
```

## Облачный режим, токены доступа и приватность

### Режим «Облако» в одно нажатие

`CloudModeService` (`lib/network/relay/cloud_mode_service.dart`) управляет
тумблером «Облако» поверх `RelayTunnelService` и KV-настроек:

- **Явное согласие**: первый `enable()` без `cloudConsentAccepted` возвращает
  состояние `needsConsent` и не запускает ни relay, ни мобильный трафик;
  `acceptConsent()` сохраняет согласие (по умолчанию разрешает мобильные
  данные, роуминг — отдельным флагом), после чего `enable()` включает режим.
- **Kill switch**: `activateKillSwitch()` мгновенно останавливает туннель и
  запрещает облачные/мобильные передачи до явного `resetKillSwitch()`;
  облако после сброса остаётся выключенным до нового `enable()`.
- **Сеть**: `wifiOnly` запрещает облако вне Wi-Fi; мобильная сеть требует
  согласия `cloudMobileDataAllowed`; роуминг дополнительно требует
  `cloudRoamingAllowed`; при экономии заряда (режим энергосбережения или
  разряженная батарея без зарядки) фоновые передачи приостанавливаются.
- **LAN↔облако**: LAN предпочтителен; при его потере поднимается облачный
  туннель, при возврате LAN туннель останавливается (если не включён
  `keepCloudWhenLanAvailable`).
- **Авто-поиск устройств**: сопряжённые устройства подключаются автоматически
  (включая keepalive и переподключение с экспоненциальным backoff);
  отозванные устройства (`DeviceRegistryService`) исключаются из авто-подключений
  и принудительно отключаются при отзыве. Токен передаётся только в query
  конкретного WebSocket-подключения и не попадает в журналы.
- **Лимиты и квитанции**: `cloudMonthlyLimitMb` (0 — без лимита) ограничивает
  облачный трафик за календарный месяц (UTC); учёт `cloudUsage` и квитанции
  `cloudReceipts` (время, peer, байты, маршрут, период) сбрасываются по месяцу;
  при исчерпании лимита туннель останавливается, состояние `limitReached`.
  LAN-трафик не расходует облачный лимит.

### Токены `CloudAccessToken`

`lib/network/relay/cloud_access_token.dart` выпускает короткоживущие токены
(по умолчанию 5 минут) с Ed25519-подписью ключа устройства:

```text
base64url(канонический JSON).base64url(подпись Ed25519)
```

Канонический JSON содержит ровно поля `v`, `self`, `peer`, `room`, `iat`,
`exp`, `nonce`, `jti` в фиксированном порядке; `room = sorted(self, peer)`
через `|`. Проверка включает подпись, каноничность, срок действия, привязку к
`self`/`peer`/`room` и список отзыва `jti`/deviceId (`CloudTokenRevocationStore`
или провайдер). Токен передаётся в `/ws?self=...&peer=...&token=<token>` или
заголовком `Authorization: Bearer <token>`; в логи и метрики он не попадает.

### Включение проверки на relay

```bash
dart run tool/relay_server.dart \
  --port 8787 \
  --auth-public-key "<base64 Ed25519 public key>"
# или: LAN_SYNC_RELAY_AUTH_PUBLIC_KEY="<key1>,<key2>" docker run ...
```

Если ключ не задан, relay работает в прежнем режиме без проверки токенов
(обратная совместимость). При заданном ключе `/ws` без валидного токена,
с просроченным/неверно подписанным токеном отвечает `401`, при несовпадении
`self`/`peer`/`room` — `403` (до WebSocket upgrade); попытки учитываются в
`lansync_relay_auth_failures_total` и `authFailuresTotal` в `/health`.
Несколько ключей через запятую позволяют доверять нескольким устройствам
одного аккаунта.

### Приватность, лимиты и стоимость трафика

Relay **не видит открытый текст**: он пересылает только WebSocket-кадры, а
поверх канала работает `SecureConnection` (X25519 + Ed25519 + AES-256-GCM);
даже при включённой проверке токенов relay видит лишь метаданные комнаты
(`self`/`peer`, время, размер кадров) и шифрованные байты. Тест
`test/v310_cloud_mode_test.dart` поднимает перехватывающий relay и проверяет,
что в пересылаемых кадрах нет открытого текста, а E2EE-пиры обмениваются
данными. Relay не хранит содержимое кадров и историю; метрики обезличены.

Ограничения и квоты: `maxFrameBytes` (16 МиБ), `maxRooms`, лимиты
подключений/комнат на IP и общий лимит, `maxBufferedBytes` (backpressure),
`roomIdleTtl`, `partialFrameTimeout`, `shutdownGracePeriod`. При включённой
проверке токенов дополнительно действуют короткий TTL токена (5 минут),
привязка к комнате и отзыв. Стоимость трафика определяет хостинг relay и
мобильный оператор: облачный режим считает байты в обе стороны и позволяет
задать месячный лимит МБ; LAN-трафик (включая Wi-Fi Direct) бесплатен и не
проходит через relay. Для продакшена ставьте relay за TLS (`wss://`) и
ограничивайте полосу пропускания на стороне reverse-proxy/хостинга; в Docker
используйте `--auth-public-key` и healthcheck `/readyz`.

## Проверка

- Два экземпляра приложения с включённым relay и одинаковым URL;
- один экземпляр ждёт `self`/`peer` в комнате, второй подключается — кадры
  идут через relay, в журнале приложения появляется соединение;
- `test/relay_server_test.dart` (33 теста; проверяются и standalone-харнессом в
  окружении без MSVC) покрывает: `/health`, `/readyz`, `/metrics`, валидацию
  параметров, pairing/пересылку, лимит кадра 1009 (включая ожидающий сокет и
  границы `== max` / `max+1`, continuation с `base + payloadLength > max`),
  лимит комнат `maxRooms` (HTTP 503 + `rejected_total{reason="too_many_rooms"}`),
  очистку комнаты и `activeConnections` при обрыве ожидающего сокета,
  нагрузочный сценарий 12 пар × 4 кадра, регрессию `activePairs` при 3+ парах,
  `RelayConfig` (env/CLI/приоритет/ошибки, огромные/переполняющие/отрицательные
  длительности, новые лимиты), валидацию конструктора без `assert`, idle TTL с
  fake clock (`sweepIdleRooms`, несколько комнат, код 4001, обновление
  активности ping/pong, метрики, активная пара не закрывается), per-IP/общие
  лимиты (429/503, освобождение слотов, конкурентные upgrade и резервация
  комнат, валидация `X-Forwarded-For`), `beginShutdown`/`stop`/restart
  (`503 draining`, новые `/ws` 503, закрытие 1001, счётчики 0, `not_ready`,
  идемпотентность, `draining=false` после остановки, отсутствие отрицательных
  резерваций при in-flight upgrade), backpressure с paused-подпиской
  медленного клиента (код 1013, метрика; тест зависит от TCP-буферов ОС),
  пересылку больших кадров, регрессии: огромная 64-битная длина continuation
  (1009, без OOM/переполнения), невалидный UTF-8 query `%FF` (400
  `invalid_peer`), дублирующиеся/пустые upgrade-заголовки (400 `upgrade_failed`
  и `101` без `Content-Length`/`Transfer-Encoding`), замена ожидающего (4000),
  анонимизацию логов, fragmentation + interleaved ping/pong, длины 126/127,
  unmasked/невалидный UTF-8/control len 126-127/close-handshake и валидацию
  close-кодов, ping timeout (1001), partial frame timeout (1008, метрики),
  обрезку close-reason по границе UTF-8;
- `test/v2_features_test.dart` — туннель `RelayTunnelService` поверх relay;
- relay не должен логировать содержимое кадров, device ID, `roomKey` и токены —
  только обезличенные события.

## v2.0: транспорт и P2P-адаптеры

- Для v2.0 реализованы чистые функции/контракты Rust-крейта `lansync_net`
  (BLAKE3/FastCDC/zstd, `.sync-tmp` → atomic rename, `.conflict-copy`, resume,
  TLS SHA-256 pinning, WoL, token bucket) и Dart `TlsCertificatePinning`
  (constant-time сравнение, ротация пинов, challenge/response против
  captive-portal spoofing).
- HTTP/3 QUIC (`axum`+`quinn`), HTTP/2 TLS 1.3, mDNS `_lansync._tcp.local`
  (`mdns-sd`) и P2P `iroh` (STUN/DERP hole punching) остаются адаптерами
  следующего слоя: они требуют нативной сборки/сетевого стенда и в текущем
  окружении не подключены. Relay/WebSocket v3.10 и E2EE `SecureConnection`
  продолжают работать без изменений; relay по-прежнему видит только
  шифрованные кадры. Production TURN/relay-хостинг, домен/TLS и проверка
  NAT/CGNAT/Wi-Fi↔LTE на реальных устройствах — внешние блокеры
  (`docs/E2E_CHECKLIST.md`).
