# Dockerfile для автономного relay-сервера LAN Sync (WebSocket, без расшифровки).
# Сборка: docker build -f deploy/relay/Dockerfile -t lan-sync-relay .
# Запуск: docker run -d --name lan-sync-relay -p 8787:8787 lan-sync-relay
# В продакшене ставьте за TLS-терминатором (nginx/Caddy/Traefik) и используйте wss://.

FROM dart:stable AS build
WORKDIR /app
COPY pubspec.yaml pubspec.lock ./
RUN dart pub get
COPY tool/relay_server.dart tool/relay_server.dart
RUN dart compile exe tool/relay_server.dart -o /app/relay_server

FROM debian:bookworm-slim
RUN useradd --system --no-create-home --shell /usr/sbin/nologin relay
COPY --from=build /app/relay_server /usr/local/bin/relay_server
USER relay
EXPOSE 8787
ENTRYPOINT ["/usr/local/bin/relay_server", "--port", "8787"]
