# Дизайн-система LAN Sync (v6)

Документ фиксирует визуальный язык, токены и правила адаптивности LAN Sync
после редизайна v6. Источник правды для кода — `lib/ui/theme.dart`
(`buildLanSyncTheme`, `LanSyncThemeTokens`, `LanSyncStatusColors`,
`LanSyncSpacing`, `LanSyncElevation`, `LanSyncMotion`, `LanSyncTypography`).

## 1. Принципы

1. **Спокойная выразительность.** Фирменный teal `#00695C` и мягкие
   тональные градиенты вместо тяжёлых теней и насыщенных заливок. Карточки
   остаются `elevation: 0`, акцент даётся цветом, формой и лёгким свечением.
2. **Единая система токенов.** Радиусы, отступы, поверхности, движение и
   типографика берутся из `LanSyncThemeTokens`/вспомогательных классов, а не
   задаются одноразовыми числами в экранах.
3. **Данные важнее декора.** Hero-блок и метрики показывают ключевое состояние
   (файлы, устройства, Vault, резервная копия, статус синхронизации) сразу, без
   прокрутки; действия — рядом с контекстом.
4. **Доступность по умолчанию.** Контраст WCAG AA (≥ 4.5:1 для текста,
   ≥ 3:1 для иконок и границ контролов), тач-таргеты ≥ 44–48 dp, осмысленные
   `Semantics`/tooltip, поддержка `reduce motion`.
5. **Адаптивность без переполнений.** Один и тот же экран работает на 320 dp с
   `textScale 2.0` и на широких 1280+ dp / 4K: контент ограничен по ширине,
   сетки перестраиваются, длинный текст обрезается или переносится.

## 2. Палитра и семантические цвета

### Акценты (`lanSyncAccentColors`)

| Ключ     | Seed      |
| -------- | --------- |
| `teal`   | `#00695C` |
| `blue`   | `#1565C0` |
| `indigo` | `#3949AB` |
| `violet` | `#7B1FA2` |
| `orange` | `#E65100` |

`ColorScheme.fromSeed` строит светлую и тёмную схемы для каждого акцента;
`theme_test.dart`/`v40_a11y_test.dart`/`v6_redesign_theme_test.dart`
проверяют контраст пар `on*/primary/secondary/tertiary/error`, поверхностей
`surface`/`surfaceContainerLow/Container/High/Highest`, а также `outline`
(≥ 3:1 к `surface` и `surfaceContainerLow`).

### Статусные цвета (`LanSyncStatusColors`)

Семантические пары `success`, `warning`, `info` с контейнерами и
`on*`-цветами для светлой и тёмной темы (подключены как `ThemeExtension`).
Используются для статусов, предупреждений и информационных баннеров; не
подменяют `error`/`errorContainer` из `ColorScheme`.

### Тональные пары

Для иконок секций, метрик и плиток используется `_tonePair` по индексу
акцента: `primaryContainer/onPrimaryContainer`,
`tertiaryContainer/onTertiaryContainer`,
`secondaryContainer/onSecondaryContainer`. Это гарантирует AA-контраст в
обеих темах.

## 3. Токены (`LanSyncThemeTokens`)

Конструктор расширен обратно совместимо: прежние 10 обязательных полей
сохранены, новые имеют значения по умолчанию.

### Поверхности и формы

| Токен            | Значение | Назначение                            |
| ---------------- | -------- | ------------------------------------- |
| `cardRadius`     | 16       | карточки, плитки действий, метрики    |
| `dialogRadius`   | 20       | диалоги, date/time picker             |
| `controlRadius`  | 12       | поля ввода, кнопки, чипы навигации    |
| `chipRadius`     | 10       | чипы                                  |
| `sheetRadius`    | 20       | нижние листы (bottom sheet)           |
| `heroRadius`     | 24       | hero-блок дашборда                    |
| `pillRadius`     | 999      | статус-пилюли, счётчики               |
| `focusRingWidth` | 2        | рамка фокуса                          |
| `minTouchTarget` | 44       | минимальный тач-таргет (навигация 48) |

Поверхностные токены: `surfaceLow` (= `surfaceContainerLow`),
`surfaceContainer`, `surfaceHigh` (= `surfaceContainerHigh`), `outline`.
Карточки: `surfaceContainerLow`, `elevation: 0`, рамка
`outlineVariant @ 0.6`, `margin: bottom 12`. Диалоги:
`surfaceContainerHigh`, `elevation: 3`, `insetPadding: 16×24`.

Hero-градиент: `heroGradientStart` (primary-тон поверх
`surfaceContainerLow`), `heroGradientEnd` (tertiary-тон),
`heroGradientHighlight` (мягкий блик). Тонировка подобрана так, чтобы
`onSurface` и `onSurfaceVariant` на крайних точках градиента оставались
≥ 4.5:1 во всех акцентах и обеих темах.

### Отступы (`LanSyncSpacing`)

`xxs 2`, `xs 4`, `sm 8`, `md 12`, `lg 16`, `xl 24`, `xxl 32`, `xxxl 48`.
Готовые наборы: `LanSyncSpacing.screen` = `fromLTRB(16, 12, 16, 4)`,
`LanSyncSpacing.card` = `all(20)`. В токенах: `spacingXs…spacingXxl`,
`cardPadding` (20), `screenPadding`.

### Высоты и подъёмы (`LanSyncElevation`)

`flat 0`, `raised 1`, `overlay 3`, `dialog 3`, `minTouchTarget 44`,
`minNavigationTarget 48`. Токены: `elevationCard`, `elevationRaised`,
`elevationDialog`, `elevationOverlay`.

### Движение (`LanSyncMotion`)

| Токен        | Значение                     |
| ------------ | ---------------------------- |
| `fast`       | 120 мс                       |
| `medium`     | 240 мс                       |
| `slow`       | 360 мс                       |
| `standard`   | `Cubic(0.2, 0.0, 0.0, 1.0)`  |
| `emphasized` | `Cubic(0.05, 0.7, 0.1, 1.0)` |
| `exit`       | `Cubic(0.3, 0.0, 1.0, 1.0)`  |

В токенах: `motionFastMs`, `motionMediumMs`, `motionSlowMs`,
`motionCurveStandard`, `motionCurveEmphasized` и геттеры
`motionFast/motionMedium/motionSlow`. `lanSyncMotion(context, duration)` и
`lanSyncCurve(context, curve)` из `widgets/brand.dart` возвращают
`Duration.zero`/`Curves.linear` при `MediaQuery.disableAnimations` или
выключенной настройке `app_motion_enabled`. `LanSyncPageTransitionsBuilder`
также отключает fade/slide при reduce motion.

### Типографика (`LanSyncTypography` и `textTheme`)

Шкала размеров: `display 28`, `title 22`, `section 16`, `body 14`,
`label 12`. Внешние шрифты не подключаются — используется
`Typography.material2021`.

`textTheme` (светлая/тёмная): `display*`/`headline*`/`titleLarge` — `w700`
с отрицательным трекингом; `titleMedium`/`titleSmall` — `w600`;
`bodyLarge` height 1.5, `bodyMedium` 1.45, `bodySmall` 1.4;
`labelLarge` `w600`, `labelMedium` `w500`. Помощники
`LanSyncTypography.display/title/section/body/label` дают готовые стили для
новых экранов (секции — `w700`).

## 4. Компонентные темы

- **Card** — `surfaceContainerLow`, радиус 16, `elevation 0`, рамка
  `outlineVariant`, `margin bottom 12`, `clipBehavior: antiAlias`.
- **Dialog** — `surfaceContainerHigh`, радиус 20, `elevation 3`,
  `insetPadding: horizontal 16 / vertical 24`, заголовок `headlineSmall w700`,
  контент `bodyMedium` с `onSurfaceVariant`.
- **Input** — `filled`, `isDense`, радиус 12, фон
  `surfaceContainerHighest @ 0.45`, `contentPadding 14×14`, обычная рамка
  `outlineVariant`, фокус — `primary` шириной 2 dp, ошибка — `error` (и в
  фокусе 2 dp), плавающая подпись меняет цвет по состоянию.
- **Кнопки** — `FilledButton`/`OutlinedButton`/`TextButton`/`ElevatedButton`:
  радиус 12, минимальная высота 44 dp, `FilledButton` без тени,
  `TextButton` минимум 48×44. `IconButton` — радиус 12, минимум 44×44,
  `tapTargetSize: padded`. `SegmentedButton` — радиус 12, высота ≥ 44.
- **Chip** — радиус 10, рамка `outlineVariant`, фон
  `surfaceContainerLow`, выбранный — `secondaryContainer`, без тени,
  `padding 8×6`, `iconTheme` 18.
- **Navigation** — `NavigationBar`: фон `surfaceContainer`, `elevation 0`,
  индикатор `secondaryContainer` радиус 12, выбранная подпись `w700`,
  иконка `onSecondaryContainer`. `NavigationRailTheme` (для вложенных
  экранов вроде V2-хаба): индикатор `secondaryContainer` радиус 12,
  выбранная подпись `w700`, иконки `onSecondaryContainer`/`onSurfaceVariant`.
- **SnackBar** — floating, `inverseSurface`, радиус 12 (сохранён инвариант
  существующих тестов), `insetPadding 16/0/16/16`.
- **ListTile** — форма радиус 12, выбранный фон `primary @ 0.08`,
  заголовок `bodyLarge w500` цвет `onSurface`, подзаголовок `bodyMedium`
  `onSurfaceVariant` height 1.4.
- **Divider** — `outlineVariant`, толщина 1.
- **Switch/Checkbox/Radio/Slider** — активные цвета `primary`,
  `onPrimary` для бегунка/галочки, disabled — `onSurface @ 0.38`.
- **ProgressIndicator** — `primary`, дорожка `surfaceContainerHighest`,
  линейный минимум 4 dp, радиус 4.
- **Badge** — `error`/`onError`, `labelSmall w700`.
- **Tooltip** — `inverseSurface`, радиус 8, `bodySmall w500`, задержка 400 мс.
- **PopupMenu / Menu / SearchBar** — `surfaceContainerHigh`/`surfaceContainer`,
  радиус 12, `elevation 3`, фокус SearchBar — `primary` 2 dp.
- **DatePicker / TimePicker** — `surfaceContainerHigh`, `elevation 3`,
  радиус 20, выбранные дни/годы — `primary/onPrimary`, циферблат —
  `dialHandColor: primary`, `dialBackgroundColor: surfaceContainerHighest`,
  выбранные часы/минуты — `primaryContainer/onPrimaryContainer`,
  AM/PM — `secondaryContainer/onSecondaryContainer`.
- **BottomSheet** — `surfaceContainerLow`, радиус верхних углов 20,
  drag-handle, `modalElevation 2`.
- **Scrollbar** — толщина 8, радиус 4, интерактивный, контрастнее при
  hover/drag.

## 5. Общие виджеты (`widgets/`)

### Бренд и движение (`brand.dart`)

`LanSyncAppearanceScope` задаёт вариант значков (`brand`/`mono`/`classic`) и
`motionEnabled`. `lanSyncReduceMotion`, `lanSyncMotion`, `lanSyncCurve`
учитывают и системный `disableAnimations`, и пользовательскую настройку.

### Выразительные примитивы (`expressive.dart`)

- **`LanSyncBrandMark`** — градиентный знак с бликом и мягкой тенью
  (brand), монохромный или классический вариант; при движении — одноразовое
  появление (scale/rotate за `motionMedium`), при reduce motion — статичен.
  `Semantics(image: true, label: 'Логотип LAN Sync')`.
- **`ExpressiveSurface`** — «аврора»-поверхность: `surfaceContainerLow` +
  полупрозрачные пятна primary/tertiary, рамка, мягкая тень. Публичный API
  сохранён (`padding`, `radius=24`, `margin`, `showGlow`).
- **`ExpressiveSectionTitle`** — градиентная икона 38×38, заголовок
  `titleMedium w700` с `Semantics(header: true)`, подзаголовок `bodySmall`;
  `trailing` переносится под заголовок, чтобы не сжимать текст на 320 dp.
- **`QuickActionTile`** — плитка быстрого действия с hover/focus/pressed,
  градиентной поверхностью, рамкой фокуса 2 dp `primary`, `AnimatedContainer`
  с reduce-motion-длительностью. `Semantics(container, button, enabled,
label)` + `ExcludeSemantics`. В широких плитках (≥ 230 dp) иконка слева,
  в узких — сверху; подписи `maxLines: 2` + ellipsis.
- **`ExpressiveStatusPill`** — pill-индикатор статуса (`background`,
  `foreground`, `icon`/`leading`, `label` с `Flexible` + ellipsis).
- **`ExpressiveMetricCard`** — «стеклянная» тональная метрика hero:
  градиент `surfaceContainerLow` с тонировкой ≤ 10%, иконка в тональном
  контейнере 38×38, значение `titleMedium w800`, подписи `labelSmall`
  `onSurfaceVariant`, `maxLines: 1` + ellipsis.
- **`SyncGauge`** — детерминированный круговой прогресс (без бесконечных
  анимаций) с градиентной дугой `accent → tertiary`, glow при `active`,
  `FittedBox` + ограничение textScale 1.4, чтобы не переполняться в 320 dp.

### Скелетоны (`skeleton.dart`)

`SkeletonBox`, `SkeletonCard`, `SkeletonList` — без бесконечных анимаций.
Градиент `surfaceContainerHigh` с мягким бликом, радиусы из токенов;
`SkeletonCard` ограничивает длинные строки доступной шириной (320 dp);
`SkeletonList` сохраняет `Semantics(label: 'Загрузка…')` + `ExcludeSemantics`.

## 6. Навигация (`app_shell.dart`)

### Широкие экраны (≥ 760 dp) — кастомный sidebar

- **760–1080 dp (компактный, 88 dp):** логотип, кнопка поиска (IconButton с
  tooltip), вертикальный список иконок с pill-индикатором активного пункта,
  tooltip и `Semantics(button, selected)`, внизу — автообновление, пауза,
  блокировка (IconButton + tooltip).
- **≥ 1080 dp (расширенный, 264 dp):** брендовый блок (логотип, «LAN Sync»,
  подпись «локальная сеть, E2EE, без облака» из существующего словаря),
  pill-кнопка поиска `Поиск и действия (Ctrl+K)`, сгруппированные пункты
  (лёгкие разделители после «Дашборда» и «Паролей») с градиентным
  pill-индикатором `secondaryContainer → secondaryContainer + primary @ 7–12%`,
  подписи `w700` у активного, `w500` у остальных, hover/focus-состояния и
  рамка фокуса 2 dp. Внизу — `AutoUpdateRailButton`, «Пауза/Возобновить»,
  «Заблокировать» с tooltip и `Semantics`.
- Список пунктов прокручивается (`Expanded` + `ListView`), бренд и нижние
  действия закреплены — нет переполнения на низких окнах.
- Контент: `Center` + `ConstrainedBox(maxWidth: 1240)`; фон `surface`.
- Активный пункт и hover-состояния анимируются `motionFast` с кривой
  `motionCurveStandard`; при reduce motion длительность 0 и кривая линейная.

### Узкие экраны (< 760 dp) — `NavigationBar`

- AppBar: заголовок раздела `titleLarge`, под ним статус-строка с цветной
  точкой и текстом фазы/peer; высота AppBar растёт с `textScale`
  (`64 + (scale-1)*46`, ограничение scale 2.0), поэтому на 320 dp при
  `textScale 2.0` нет вертикального переполнения.
- Действия AppBar: автообновление, поиск, пауза/возобновить, блокировка
  (все tooltip сохранены).
- `NavigationBar` (5 слотов: Дашборд, Категории, Пароли, Чат, Ещё) с
  темой из токенов (индикатор радиус 12, фон `surfaceContainer`, `elevation 0`,
  выбранная подпись `w700`), верхняя рамка `outlineVariant @ 0.6`.
  Вкладки «Устройства»/«Журнал» подсвечивают слот «Ещё».
- Лист «Ещё разделы и инструменты»: `showDragHandle`, `isScrollControlled`,
  тональные иконки 40×40, выбранный пункт — `secondaryContainer` + галочка,
  прокручиваемый список (320 dp + `textScale 2.0` без overflow).

### Сохранённое поведение

Горячие клавиши (`Ctrl+R/P/L/K`, `Ctrl+/`, `F1`, `Ctrl+1…6`), drag&drop,
deep links (`lansync://`, плитки, toast-действия), reauth перед Vault,
вызовы/видео-оверлей, онбординг, автообновление и блокировка не изменены.

## 7. Дашборд (`dashboard_screen.dart`)

- **Hero-блок:** градиентная поверхность `heroGradientStart → surfaceLow →
heroGradientEnd` с декоративными кругами, рамкой и мягкой тенью; логотип,
  «LAN Sync», подпись устройства, статус-пилюля (`ExpressiveStatusPill`:
  «Защищено»/«Синхронизация»/«Пауза»/«Ошибка»). На узкой ширине (< 360 dp
  внутри карточки) статус-пилюля переносится под заголовок — нет overflow
  на 320 dp.
- **Метрики:** 4 `ExpressiveMetricCard` (файлы в индексе, устройства, записи
  Vault, резервная копия) в сетке 4/2/1 колонки (`≥ 620 / ≥ 420 / меньше`).
- **Действия hero:** «Синхронизировать сейчас», «Отправить файлы», «Поиск и
  действия · Ctrl+K» + подсказка горячих клавиш на Windows. Кнопки вынесены
  из-под `ExcludeSemantics`, поэтому доступны скринридеру; обзорный
  `Semantics`-label «Обзор LAN Sync: …» относится только к заголовку и
  метрикам.
- **Быстрые действия:** сетка `QuickActionTile` (4/3/2/1 колонки), все
  прежние 12/13 плиток и ключ `v2-hub-quick-action` сохранены.
- **Секции:** состояние синхронизации (gauge, ошибки/пауза в тональных
  баннерах), центр передач, сопряжённые устройства (пустое состояние и
  строки с pill «В сети/Не в сети»), последние события, лимиты (чипы с
  контрастными цветами), LAN Clipboard (вкладки/шаблоны/тумблеры),
  удалённый проводник, очистка телефона/подсказка для ПК, дубликаты,
  история LAN Clipboard (заголовок `ExpressiveSectionTitle`).
- **Адаптив:** `Center` + `ConstrainedBox(maxWidth: 1360)` для 4K;
  на ≥ 1100 dp — двухпанельная раскладка 3:2; на узких — один столбец.
  Все тексты/кнопки/ключи/диалоги/таймеры сохранены.

## 8. Пустые, загрузочные и ошибочные состояния

- **Загрузка:** `SkeletonList`/`SkeletonCard` для списков и диалогов,
  `CircularProgressIndicator` для точечной занятости; скелетоны не анимируются
  бесконечно и имеют семантическую метку «Загрузка…».
- **Пусто:** иконка + пояснение + действие (например, «Открыть мои
  устройства» в карточке устройств; пустые состояния передач/событий/
  истории — в тональных контейнерах `surfaceContainerHigh @ 0.5`).
- **Ошибка:** `errorContainer/onErrorContainer` с рамкой `error @ 0.22`,
  текст ошибки и кнопка «Повторить» там, где действие доступно; пауза
  (`waitingForCharge`/`lowDisk`) — отдельный тональный баннер с иконкой.
- **Занятость:** кнопки блокируются (`onPressed: null`), показывают
  `hourglass_top_rounded`/прогресс; `SnackBar` сообщает результат.

## 9. Адаптивность 320 dp – 4K

| Диапазон          | Поведение                                                                                                             |
| ----------------- | --------------------------------------------------------------------------------------------------------------------- |
| < 420 dp (320 dp) | 1 колонка метрик/плиток, hero-заголовок в столбик, AppBar с адаптивной высотой, `NavigationBar`, контент `padding 16` |
| 420–620 dp        | 2 колонки метрик, плитки 1–2 колонки                                                                                  |
| 620–760 dp        | метрики 4 колонки, плитки 2–3 колонки, `NavigationBar`                                                                |
| 760–1080 dp       | компактный sidebar 88 dp, контент до 1240 dp, дашборд 1 колонка до 1100                                               |
| ≥ 1080 dp         | расширенный sidebar 264 dp с брендом; дашборд 2 панели при ≥ 1100                                                     |
| ≥ 1360 dp / 4K    | контент дашборда ограничен 1360 dp и центрируется, в shell — 1240 dp                                                  |

Правила вёрстки: заголовки/подписи `maxLines` + `ellipsis`, строки с
иконкой и текстом — `Expanded`/`Flexible`, кнопки с длинными подписями —
`Wrap`/перенос, фиксированные размеры (gauge, иконки) — с `FittedBox` или
ограничением масштаба текста там, где иначе неизбежно переполнение.

## 10. Доступность

- **WCAG AA:** текст ≥ 4.5:1, иконки/границы ≥ 3:1; проверяется
  `lanSyncContrastRatio` в `theme_test.dart`, `v40_a11y_test.dart` и
  `v6_redesign_theme_test.dart` (включая hero-градиенты, тональные метрики,
  активный pill sidebar и `outline`).
- **Тач-таргеты:** кнопки/поля ≥ 44 dp, пункты навигации ≥ 48 dp,
  `IconButton` минимум 44×44; чипы — компактные, но с осмысленной зоной
  нажатия.
- **Semantics:** составные элементы (метрики/плитки/бренд/пилюли/скелетоны)
  используют `Semantics(container: true, label: …)` + `ExcludeSemantics`;
  интерактивные плитки — `button`, `enabled`, `selected` (sidebar);
  заголовки секций — `header: true`; иконки-кнопки имеют `tooltip`.
- **Фокус и клавиатура:** видимая рамка фокуса 2 dp `primary` у пунктов
  sidebar и `QuickActionTile`, `focusColor`/`hoverColor` из темы, InkWell
  активируется Enter/Space, сохранены глобальные и вкладочные шорткаты.
- **Reduce motion:** `MediaQuery.disableAnimations` или `motionEnabled=false`
  отключают появление бренд-знака, анимации pill/hover (длительность 0,
  линейная кривая), transition-анимации страниц и темы (`LanSyncApp`).

## 11. UX-доноры (только идеи и паттерны)

Подробности и лицензии — в `docs/DONORS.md`. Код доноров не копировался.

| Донор                      | Что взято на уровне UX в редизайне v6                                                                                                                                              |
| -------------------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| **Immich**                 | «Личное облако» как спокойный дашборд: hero со статусом и ключевыми метриками, мягкие тональные карточки, аккуратные пустые состояния без визуального шума                         |
| **Syncthing**              | Прозрачный статус синхронизации: фаза, peer, прогресс-кольцо, ошибки/пауза отдельными баннерами, понятные действия «Синхронизировать сейчас»/«Пауза»                               |
| **LocalSend**              | Быстрые действия в один тап («Быстрая отправка», «Отправить файлы»), крупные плитки с иконкой и короткой подсказкой, дружелюбные пустые состояния                                  |
| **KDE Connect**            | LAN Clipboard и устройства как первые-class секции: вкладки Текст/Изображение/Файлы, тумблеры автоотправки, карточка устройств со статусом «В сети» и действием «Найти устройство» |
| **Open WebUI / LibreChat** | Чистая информационная иерархия настроек и секций: заголовок с иконкой, тональные группы, предсказуемые состояния загрузки/ошибки, спокойная плотность                              |
| **Jan**                    | Локальный хаб как отдельная плитка «V2: AI и медиатека» и лист «Все инструменты»: инструменты сгруппированы, доступны из палитры и не перегружают основной экран                   |

## 12. Что изменено в v6

- `lib/ui/theme.dart`: расширены `LanSyncThemeTokens` (spacing, радиусы
  hero/pill/sheet, elevation, поверхности, hero-градиент, motion-кривые и
  длительности, типографические размеры); добавлены `LanSyncSpacing`,
  `LanSyncElevation`, `LanSyncMotion`, `LanSyncTypography`; переработаны
  компонентные темы (кнопки 44 dp, иконки 44 dp, `NavigationBar` на
  `surfaceContainer`, `ChipTheme`, `DatePickerThemeData`,
  `TimePickerThemeData`, `DialogThemeData.insetPadding` и др.) при сохранении
  всех существующих радиусов/цветов/контрастов.
- `lib/ui/app_shell.dart`: кастомный адаптивный sidebar (88/264 dp) с
  бренд-блоком, pill-навигацией, hover/focus/Semantics, адаптивный AppBar с
  растущей высотой, обновлённый `NavigationBar` и лист «Ещё»; вся логика
  (шорткаты, drag&drop, deep links, reauth, вызовы) сохранена.
- `lib/ui/widgets/brand.dart`: добавлен `lanSyncCurve`, учтён reduce motion.
- `lib/ui/widgets/expressive.dart`: обновлены `LanSyncBrandMark` (градиент,
  блик, одноразовая анимация), `ExpressiveSurface`, `ExpressiveSectionTitle`,
  `QuickActionTile` (hover/focus/disabled, семантика), `SyncGauge` (градиентная
  дуга, защита от overflow); добавлены `ExpressiveStatusPill` и
  `ExpressiveMetricCard`.
- `lib/ui/widgets/skeleton.dart`: токены, ограничение ширины строк, мягкий
  градиент, сохранена семантика загрузки.
- `lib/ui/dashboard/dashboard_screen.dart`: новый hero с градиентом,
  статус-пилюлей и метриками, обновлённые карточки/устройства/пустые
  состояния/история, ограничение ширины 1360 dp, доступные кнопки hero,
  сохранены все действия, ключи, тексты и тесты.
- Новые тесты: `test/v6_redesign_theme_test.dart`,
  `test/v6_redesign_ui_test.dart`.
- Не изменялись: l10n-словари, `lib/ui/v2/**`, `lib/v2/**`, `lib/main.dart`,
  `providers.dart`, `pubspec.yaml`, CI и прочие экраны.
