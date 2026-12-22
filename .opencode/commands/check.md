---
description: Полный quality gate изменений LAN Sync (analyze, тесты CI, сборки)
---

Проверь качество текущих изменений LAN Sync по навыку `lan-sync-testing` (загрузи его через skill).

1. Покажи `git status --short` и `git diff --stat`, проверь изменения на регрессии и незавершённые места.
2. Запусти `flutter analyze --no-pub` (при необходимости добавь `D:\tools\flutter\bin` и `D:\tools\flutter\bin\cache\dart-sdk\bin` в PATH). Исправь все замечания до `No issues found!`.
3. Если менялась Drift-схема — запусти `dart run build_runner build --delete-conflicting-outputs` и проверь сгенерированный `app_database.g.dart`.
4. Если анализ чистый, а изменения ещё не запушены — закоммить осмысленным сообщением, запушь в `main` и дождись завершения GitHub Actions (`gh run list`, `gh run view <runId> --json status,conclusion,jobs`). При падении любого job'а скачай лог, исправь, повтори пуш и снова дождись зелёного CI.
5. Не завершай работу, пока `flutter analyze`, `Analyze & tests`, `Android APK` и `Windows x64` не станут зелёными, а `git status --short` — пустым. Отчитайся по-русски: что изменено, результаты проверок, номер коммита и ссылку на CI-run.
