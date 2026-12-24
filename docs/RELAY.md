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

## Проверка

- Два экземпляра приложения с включённым relay и одинаковым URL;
- один экземпляр ждёт `self`/`peer` в комнате, второй подключается — кадры
  идут через relay, в журнале приложения появляется соединение;
- тест `test/v2_features_test.dart` / `test/relay*` проверяет loopback-сценарий;
- relay не должен логировать содержимое кадров и токены — только факт
  подключения/ожидания комнаты.
