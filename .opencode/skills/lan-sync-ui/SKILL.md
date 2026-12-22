---
name: LAN Sync UI & Design
description: Design and review LAN Sync UI (Material 3, teal brand, l10n_ui Text, accessibility, responsive desktop/mobile layouts, states)
---

# UI/UX LAN Sync

Проект использует Material 3 через пакет `material_ui`. Для дизайн-задач также подключай глобальные навыки `frontend-design`, `no-slop-ui`, `a11y-debugging` и плагин `opencode-design-system`.

## Визуальная система

- **Тема:** `lib/ui/theme.dart` — `ColorScheme.fromSeed`; бренд `#00695C` (teal), акценты: `teal #00695C`, `blue #1565C0`, `indigo #3949AB`, `violet #7B1FA2`, `orange #E65100`. Режимы: system/light/dark, выбор в настройках (`KvKeys.appThemeMode`, `appAccent`).
- **Формы:** карточки `elevation 0`, фон `surfaceContainerLow`, радиус 16, `margin bottom 12`; диалоги — радиус 20; `InputDecoration`/кнопки — радиус 12; чипы — радиус 10; `SnackBar` — floating. Плотность `standard`.
- **Типографика:** стандартная Material 3 (`theme.textTheme`), заголовки экранов `titleLarge` + `FontWeight.w700`, секции `titleMedium` + `w700`, подписи `bodySmall` цвет `onSurfaceVariant`.
- **Отступы:** экранные секции — `EdgeInsets.fromLTRB(16, 12, 16, 4)`; карточки настроек — `Padding(20)`; списки — `ListView` с `Divider(height: 1)`; диалоги — `AlertDialog` с `icon:` и `SizedBox(width: ..., height: ...)`.
- **Адаптивность:** `AppShell` (`lib/ui/app_shell.dart`) — `NavigationRail` при ширине ≥ 760 (расширенный ≥ 1080), `NavigationBar` на узких экранах; контент `ConstrainedBox(maxWidth: 1240)`; диалоги рассчитаны на 420–860 px и прокручиваются.
- **Иконки:** `Icons.*_rounded`, `*_outlined` для действий; ведущая иконка в `_SectionHeader`/`AlertDialog.icon`.

## Правила кода UI

1. Импорт: `import '../l10n_ui.dart';` (относительный путь до `lib/ui/l10n_ui.dart`) — реэкспорт `material_ui` с переводящим `Text`. **Не импортируй `package:material_ui/material_ui.dart` напрямую.**
2. Локализация: статические русские строки в `Text('...')` переводятся автоматически по словарю `lib/l10n/translations_en.dart`; новые строки добавляй в словарь (или используй `context.tr('...')` для `labelText`, `tooltip`, `hintText`, `SnackBar`). Английский перевод обязателен для всех новых пользовательских строк.
3. Состояния: загрузка (`CircularProgressIndicator`), пусто (иконка + пояснение + действие), ошибка (текст + «Повторить»), занятость (`_busy`/`_sending`, блокировка кнопок), подтверждение опасных действий (`showDialog<bool>`), результат (`SnackBar`).
4. Доступность: `Semantics(container: true, label: '...')` + `ExcludeSemantics` для составных элементов (например, `TransferRecordTile`, индикатор стойкости пароля); осмысленные `tooltip` у иконок-кнопок; тач-таргеты не меньше 40×40; не полагайся только на цвет.
5. Не оставляй кнопок-заглушек: каждое действие должно иметь обработчик, ошибки ловить и показывать пользователю.
6. Секреты и токены (пароли, Vault, токены веб-доступа/моста) не показывай без явного действия и не логируй; для копирования — `Clipboard.setData`.
7. Тяжёлые операции не выполняй в `build`; используй `initState` + `addPostFrameCallback`, `unawaited(...)`, отменяй подписки/контроллеры в `dispose`.

## Где смотреть примеры

- Экран настроек с секциями: `lib/ui/settings/devices_security_screen.dart`, `lib/ui/settings/reliability_sections.dart`, `lib/ui/settings/automation_rules_section.dart`.
- Дашборд и центр передач: `lib/ui/dashboard/dashboard_screen.dart`, `transfer_center_dialog.dart`, `remote_browser_dialog.dart`.
- Vault: `lib/ui/vault_ui/passwords_contacts_screen.dart`, `vault_extras_tabs.dart`.
- Чат: `lib/ui/chat/chat_screen.dart`.
- Диалоги/подтверждения: `lib/ui/settings/trash_dialog.dart`, `lib/ui/widgets/reauth_dialog.dart`.

## Чек-лист перед завершением UI-задачи

- [ ] `flutter analyze --no-pub` — 0 issues.
- [ ] Новые строки переведены (словарь/`context.tr`), нет «сырых» русских tooltip/labelText без EN-пары.
- [ ] Проверены узкий (Android) и широкий (Windows) layouts, переполнения (`Flexible`/`Expanded`/`maxLines`/`overflow`).
- [ ] Все состояния (loading/empty/error/busy) и ошибки обработаны.
- [ ] `Semantics`/tooltip для новых интерактивных элементов и составных карточек.
- [ ] Если менялся дизайн-паттерн — обнови `lib/ui/theme.dart` или этот навык, а не одноразовые цвета в экране.
