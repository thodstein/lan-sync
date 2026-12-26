# Dockerfile для автономного relay-сервера LAN Sync (Relay 2.0).
# Сборка: docker build -f deploy/relay/Dockerfile -t lan-sync-relay .
# Запуск: docker run -d --name lan-sync-relay -p 8787:8787 lan-sync-relay
# В продакшене ставьте за TLS-терминатором (nginx/Caddy/Traefik) и используйте wss://.
#
# tool/relay_server.dart самодостаточен (только dart: библиотеки), поэтому
# pubspec приложения и Flutter SDK для сборки не нужны.
#
# Версии закреплены: dart:3.14.5 (образ на Debian 13 trixie) для сборки,
# debian:trixie-slim для runtime — тот же Debian release и glibc. Дополнительно
# копируем /runtime/ из build-образа (официальный паттерн Dart AOT), чтобы
# загрузчик/системные библиотеки AOT-бинарника точно совпадали со сборкой.

FROM dart:3.14.5 AS build
WORKDIR /app
COPY tool/relay_server.dart tool/relay_server.dart
RUN dart compile exe tool/relay_server.dart -o /app/relay_server

FROM debian:trixie-slim
RUN apt-get update \
    && apt-get install -y --no-install-recommends curl ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --no-create-home --shell /usr/sbin/nologin relay

COPY --from=build /runtime/ /
COPY --from=build /app/relay_server /usr/local/bin/relay_server

# Дефолты RelayConfig; переопределяйте через -e RELAY_* или аргументы образа.
ENV RELAY_HOST=0.0.0.0 \
    RELAY_PORT=8787 \
    RELAY_MAX_ROOMS=4096 \
    RELAY_MAX_FRAME_BYTES=16777216 \
    RELAY_MAX_ENDPOINT_ID_LENGTH=128 \
    RELAY_ROOM_IDLE_TTL=5m \
    RELAY_SWEEP_INTERVAL=30s \
    RELAY_MAX_CONNECTIONS_PER_IP=64 \
    RELAY_MAX_ROOMS_PER_IP=64 \
    RELAY_MAX_CONNECTIONS_TOTAL=10000 \
    RELAY_MAX_BUFFERED_BYTES=4194304 \
    RELAY_SHUTDOWN_GRACE_PERIOD=5s \
    RELAY_PING_INTERVAL=30s \
    RELAY_PARTIAL_FRAME_TIMEOUT=30s \
    RELAY_TRUST_PROXY_HEADERS=false

USER relay
EXPOSE 8787
STOPSIGNAL SIGTERM

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD-SHELL curl -fsS "http://127.0.0.1:${RELAY_PORT:-8787}/readyz" >/dev/null || exit 1

ENTRYPOINT ["/usr/local/bin/relay_server"]
