# Relay-сервер LAN Sync (удалённый доступ вне LAN)

`tool/relay_server.dart` — автономный WebSocket-relay, который сводит два
устройства в комнату `sorted(self, peer)` и прозрачно передаёт кадры E2EE.
Relay **не хранит и не расшифровывает** данные: рукопожатие X25519 + Ed25519
и AES-256-GCM выполняются на устройствах LAN Sync.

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
        proxy_read_timeout 3600s;
    }
}
```

## Служебные эндпоинты, лимиты и мониторинг

- `GET /health` — JSON-сводка (`status`, `uptimeSeconds`, `rooms`,
  `waitingEndpoints`, `activeConnections`, `activePairs`, `connectionsTotal`,
  `framesForwarded`, `bytesForwarded`, `maxFrameBytes`, `maxRooms`) для
  балансировщика/проверок доступности. Не раскрывает ID устройств и содержимое.
- `GET /metrics` — метрики Prometheus: `lansync_relay_rooms`,
  `lansync_relay_waiting_endpoints`, `lansync_relay_active_connections`,
  `lansync_relay_active_pairs`, `lansync_relay_connections_total`,
  `lansync_relay_frames_forwarded_total`, `lansync_relay_bytes_forwarded_total`,
  `lansync_relay_uptime_seconds`,
  `lansync_relay_rejected_total{reason="..."}`.
- Валидация: `self`/`peer` — 1–128 символов `[A-Za-z0-9._:-]`, должны
  отличаться; при превышении `maxRooms` (4096) новый ожидающий сокет получает
  `503`; кадр больше `maxFrameBytes` (16 МиБ) закрывает пару с кодом `1009`.
- Relay только пересылает уже зашифрованные E2EE-кадры и не логирует их
  содержимое.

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

Nginx healthcheck:

```nginx
location = /health {
    proxy_pass http://127.0.0.1:8787/health;
    access_log off;
}
```

## Проверка

- Два экземпляра приложения с включённым relay и одинаковым URL;
- один экземпляр ждёт `self`/`peer` в комнате, второй подключается — кадры
  идут через relay, в журнале приложения появляется соединение;
- `test/relay_server_test.dart` проверяет loopback-сценарии: `/health`,
  `/metrics`, валидацию параметров, pairing/пересылку, лимит кадра 1009,
  лимит комнат `maxRooms` (HTTP 503 + `rejected_total{reason="too_many_rooms"}`),
  очистку комнаты и `activeConnections` при обрыве ожидающего сокета, а также
  нагрузочный сценарий 12 пар × 4 кадра с проверкой счётчиков
  `frames_forwarded_total`/`connections_total`; закрытие сокета учитывается
  по `onDone`/`onError` потока (а не только по `socket.done`), поэтому
  одновременное закрытие пар не оставляет «зависших» соединений;
- `test/v2_features_test.dart` — туннель `RelayTunnelService` поверх relay;
- relay не должен логировать содержимое кадров и токены — только факт
  подключения/ожидания комнаты.
