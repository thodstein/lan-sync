---
description: Диагностировать и исправить упавший CI LAN Sync
---

Исправь упавший CI по навыку `lan-sync-testing` (загрузи его через skill).

1. Найди последний упавший запуск: `gh run list --limit 5`, `gh run view <runId> --json status,conclusion,jobs`.
2. Для упавшего job'а получи job id и скачай лог: `gh api repos/thodstein/lan-sync/actions/jobs/<jobId>/logs` в файл; учти, что сеть GitHub может периодически давать TLS timeout — повторяй запрос.
3. Найди корневую причину (не маскируй симптом), внеси исправление, при необходимости добавь/обнови тест в `test/`.
4. `flutter analyze --no-pub` → 0 issues; закоммить и запушь; дождись зелёного CI (analyze+tests, Android APK, Windows x64). При необходимости повтори цикл. Не завершай, пока CI не станет полностью зелёным. Дополнительный контекст: $ARGUMENTS
