---
description: Выпустить новый релиз LAN Sync (версия, CI, тег, GitHub Release)
---

Выпусти новый релиз LAN Sync строго по навыку `lan-sync-release` (загрузи его через skill). Аргументы (если заданы) — желаемая версия/уровень бампа: $ARGUMENTS

Кратко: определи версию, обнови `pubspec.yaml`, дефолты `AppVersion` в `lib/core/updates/update_service.dart`, `installer/lan_sync.iss`, README; проверь `flutter analyze --no-pub`; закоммить и запушь в `main`; дождись зелёного CI; поставь и запушь тег `vX.Y.Z`; дождись успешного workflow Release; проверь, что релиз опубликован и содержит 8 ассетов; убедись, что `git status` чистый. Не останавливайся при ошибках — исправляй и продолжай до полного завершения. Отчитайся ссылкой на релиз и итогами проверок.
