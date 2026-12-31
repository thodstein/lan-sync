import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_test/flutter_test.dart';
import 'package:lan_sync/core/rules/rule_revision_store.dart';
import 'package:lan_sync/core/rules/rules_engine.dart';
import 'package:lan_sync/ui/l10n_ui.dart';
import 'package:lan_sync/ui/settings/automation_rules_section.dart';

import 'helpers/test_services.dart';

Future<void> _settle(WidgetTester tester, {int rounds = 4}) async {
  for (var i = 0; i < rounds; i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition, {
  int maxRounds = 200,
}) async {
  for (var i = 0; i < maxRounds && !condition(); i++) {
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  if (condition()) {
    await tester.pump(const Duration(milliseconds: 220));
  }
}

Future<void> _tap(
  WidgetTester tester,
  Finder finder, {
  bool settle = true,
}) async {
  await tester.pump(const Duration(milliseconds: 50));
  await tester.tap(finder);
  if (settle) {
    await _settle(tester);
  } else {
    await tester.pump(const Duration(milliseconds: 250));
  }
}

Future<void> _pumpSection(
  WidgetTester tester,
  TestServices test, {
  RulesEngine? engine,
  Size size = const Size(1800, 5200),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    testApp(
      test,
      Scaffold(
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(12),
          child: AutomationRulesSection(engine: engine),
        ),
      ),
    ),
  );
  await _settle(tester, rounds: 5);
  expect(tester.takeException(), isNull);
}

Finder _field(String label) => find.byWidgetPredicate(
  (w) => w is TextField && w.decoration?.labelText == label,
);

Finder _dropdown(String label) => find.byWidgetPredicate(
  (w) => w is DropdownButtonFormField && w.decoration.labelText == label,
);

Future<void> _selKey(WidgetTester tester, String key, String option) async {
  await _tap(tester, find.byKey(ValueKey<String>(key)));
  await _settle(tester, rounds: 2);
  await _tap(tester, find.text(option).last);
  await _settle(tester, rounds: 2);
}

Future<void> _selDropdown(
  WidgetTester tester,
  String label,
  String option,
) async {
  await _tap(tester, _dropdown(label));
  await _settle(tester, rounds: 2);
  await _tap(tester, find.text(option).last);
  await _settle(tester, rounds: 2);
}

Future<void> _open(WidgetTester tester) async {
  await _tap(tester, find.text('Своё правило'));
  await _until(
    tester,
    () => find.text('Новое правило автоматизации').evaluate().isNotEmpty,
  );
  await _settle(tester, rounds: 2);
}

Future<void> _submit(WidgetTester tester) async {
  await _tap(tester, find.byKey(const ValueKey('rule-submit')));
  await _settle(tester, rounds: 3);
}

Future<void> _waitClosed(WidgetTester tester) async {
  await _until(
    tester,
    () => find.text('Новое правило автоматизации').evaluate().isEmpty,
  );
  await _settle(tester, rounds: 4);
}

Future<void> _error(WidgetTester tester, String text) async {
  expect(find.text(text), findsWidgets);
  expect(find.text('Новое правило автоматизации'), findsOneWidget);
}

class _StubRulesEngine extends RulesEngine {
  _StubRulesEngine({required super.db});

  bool failList = true;
  bool failRollback = true;
  bool failAllowlist = true;
  bool failApprove = true;
  bool failSetEnabled = true;
  bool failRemove = true;
  bool failSave = true;
  bool failClear = true;

  final List<AutomationRule> rules = <AutomationRule>[
    const AutomationRule(
      id: 'stub-1',
      name: 'Стабовое правило',
      type: AutomationRuleType.schedule,
      action: AutomationRuleAction.pause,
    ),
  ];
  final List<RuleHistoryEntry> history = <RuleHistoryEntry>[
    RuleHistoryEntry(
      id: 'h1',
      ruleId: 'stub-1',
      ruleName: 'Стабовое правило',
      trigger: 'schedule',
      action: 'webhook',
      status: 'ok',
      message: 'ok',
      at: DateTime.utc(2026, 12, 29).millisecondsSinceEpoch,
    ),
  ];
  static const RuleRevision revision = RuleRevision(
    id: 'rev-1',
    at: 0,
    rulesJson: '[]',
    sha256: 'abcdef0123456789abcdef0123456789',
    ruleCount: 1,
  );

  @override
  Future<List<AutomationRule>> loadRules() async => rules;

  @override
  Future<List<RuleHistoryEntry>> loadHistory() async => history;

  @override
  List<AutomationRule> templates() => const <AutomationRule>[
    AutomationRule(
      id: 'tpl-stub',
      name: 'Шаблон-заглушка',
      type: AutomationRuleType.schedule,
      action: AutomationRuleAction.pause,
    ),
  ];

  @override
  Future<List<AutomationRule>> setRuleEnabled(String id, bool enabled) async {
    if (failSetEnabled) {
      throw StateError('toggle boom');
    }
    return rules;
  }

  @override
  Future<List<AutomationRule>> removeRule(String id) async {
    if (failRemove) {
      throw StateError('remove boom');
    }
    return rules;
  }

  @override
  Future<void> saveRules(
    List<AutomationRule> rules, {
    String? rollbackOf,
  }) async {
    if (failSave) {
      throw StateError('save boom');
    }
  }

  @override
  Future<void> clearHistory() async {
    if (failClear) {
      throw StateError('clear boom');
    }
  }

  @override
  Future<List<RuleRevision>> listRevisions() async {
    if (failList) {
      throw StateError('revisions boom');
    }
    return const <RuleRevision>[revision];
  }

  @override
  Future<RuleRollbackResult> rollbackRevision(String id) async {
    if (failRollback) {
      throw StateError('rollback boom');
    }
    return const RuleRollbackResult(
      revision: revision,
      rules: <AutomationRule>[],
      legacyUnsigned: false,
      rolledBackFrom: 'rev-1',
    );
  }

  @override
  Future<List<String>> loadWebhookAllowlist() async {
    if (failAllowlist) {
      throw StateError('allowlist boom');
    }
    return <String>['https://hooks.example.com'];
  }

  @override
  Future<void> saveWebhookAllowlist(List<String> origins) async {
    if (failAllowlist) {
      throw StateError('allowlist save boom');
    }
  }

  @override
  Future<void> approveScript(String path) async {
    if (failApprove) {
      throw StateError('approve boom');
    }
  }

  @override
  Future<bool> isScriptApproved(String path) async => false;
}

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  testWidgets(
    'AutomationRulesSection: список, история, шаблоны, dry-run, ревизии',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await tester.runAsync(() async {
          final engine = test.services.rules;
          const rule1 = AutomationRule(
            id: 'r-1',
            name: 'Ночное окно',
            type: AutomationRuleType.schedule,
            action: AutomationRuleAction.pause,
            daysMask: 127,
            startMinute: 1380,
            endMinute: 420,
          );
          const rule2 = AutomationRule(
            id: 'r-2',
            name: 'Webhook событие',
            type: AutomationRuleType.deviceConnected,
            action: AutomationRuleAction.webhook,
            webhookUrl: 'https://hooks.example.com/hook',
          );
          await engine.saveRules(<AutomationRule>[rule1]);
          await engine.saveRules(<AutomationRule>[rule1, rule2]);
          await engine.recordHistory(
            RuleHistoryEntry(
              id: 'h-ok',
              ruleId: 'r-2',
              ruleName: 'Webhook событие',
              trigger: 'deviceConnected',
              action: 'webhook',
              status: 'ok',
              message: 'HTTP 200',
              at: DateTime.utc(2026, 12, 29, 10).millisecondsSinceEpoch,
            ),
          );
          await engine.recordHistory(
            RuleHistoryEntry(
              id: 'h-err',
              ruleId: 'r-1',
              ruleName: '',
              trigger: 'custom',
              action: 'custom-action',
              status: 'error',
              message: '',
              at: DateTime.utc(2026, 12, 29, 9).millisecondsSinceEpoch,
            ),
          );
          await engine.recordHistory(
            RuleHistoryEntry(
              id: 'h-skip',
              ruleId: 'r-1',
              ruleName: '',
              trigger: '',
              action: 'notify',
              status: 'skipped',
              message: '',
              at: DateTime.utc(2026, 12, 29, 8).millisecondsSinceEpoch,
            ),
          );
          await engine.recordHistory(
            RuleHistoryEntry(
              id: 'h-info',
              ruleId: 'r-1',
              ruleName: 'Ночное окно',
              trigger: 'schedule',
              action: 'pause',
              status: 'unknown',
              message: '',
              at: DateTime.utc(2026, 12, 29, 7).millisecondsSinceEpoch,
            ),
          );
        });
        await _pumpSection(tester, test);
        await _until(
          tester,
          () => find.text('Активные правила (2)').evaluate().isNotEmpty,
        );
        expect(find.text('Ночное окно'), findsOneWidget);
        expect(find.text('Webhook событие'), findsOneWidget);
        expect(
          find.textContaining('Расписание · Отложить / запретить'),
          findsWidgets,
        );
        expect(
          find.textContaining('Подключение устройства · HTTP-запрос'),
          findsWidgets,
        );
        expect(find.textContaining('HTTP 200'), findsOneWidget);
        expect(find.text('История срабатываний (4)'), findsOneWidget);

        await _tap(tester, find.byType(Switch).first);
        await _settle(tester, rounds: 3);
        final rules = await tester.runAsync(
          () => test.services.rules.loadRules(),
        );
        expect(rules!.first.enabled, isFalse);
        await _tap(tester, find.byType(Switch).first);
        await _settle(tester, rounds: 2);

        await _tap(tester, find.byTooltip('Проверка правила (dry-run)').first);
        await _until(
          tester,
          () => find.text('Проверка правила (dry-run)').evaluate().isNotEmpty,
        );
        expect(find.text('Ночное окно'), findsWidgets);
        await tester.tap(find.text('Закрыть').last);
        await _settle(tester, rounds: 2);

        final chips = find.byType(ActionChip);
        expect(chips, findsWidgets);
        final label =
            (tester.widget<ActionChip>(chips.first).label as Text).data;
        await _tap(tester, chips.first);
        await _settle(tester, rounds: 5);
        expect(find.textContaining('Шаблон «$label» добавлен'), findsOneWidget);

        await _tap(tester, find.byTooltip('Удалить').first);
        await _settle(tester, rounds: 4);
        expect(
          find.textContaining('Правило «Ночное окно» удалено'),
          findsOneWidget,
        );

        await _tap(tester, find.byTooltip('Обновить').first);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Очистить историю'));
        await _until(
          tester,
          () =>
              find.text('Очистить историю срабатываний?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Очистить историю'));
        await _until(
          tester,
          () =>
              find.text('Очистить историю срабатываний?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Очистить').last);
        await _until(
          tester,
          () => find
              .textContaining('История срабатываний очищена')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.text('Срабатываний пока не было.'), findsOneWidget);

        // Ревизии.
        await _tap(tester, find.byKey(const ValueKey('rule-revisions-button')));
        await _until(
          tester,
          () => find.text('История версий').evaluate().isNotEmpty,
        );
        await _settle(tester, rounds: 4);
        expect(find.textContaining('SHA-256:'), findsWidgets);
        await _tap(tester, find.text('Восстановить').first);
        await _until(
          tester,
          () => find
              .text('Восстановить правила из этой версии?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Восстановить').first);
        await _until(
          tester,
          () => find
              .text('Восстановить правила из этой версии?')
              .evaluate()
              .isNotEmpty,
        );
        await tester.tap(find.text('Восстановить').last);
        await _until(
          tester,
          () => find
              .textContaining('Правила восстановлены')
              .evaluate()
              .isNotEmpty,
        );
        expect(find.textContaining('Правила восстановлены'), findsOneWidget);

        await _open(tester);
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        expect(find.text('Новое правило автоматизации'), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets(
    'AutomationRulesSection: конструктор правил, типы, действия, условия',
    (tester) async {
      final test = await createTestServices(tester, isAndroid: true);
      try {
        await _pumpSection(tester, test);
        await _until(
          tester,
          () => find.textContaining('Активные правила').evaluate().isNotEmpty,
        );

        // 1. Расписание.
        await _open(tester);
        await tester.enterText(_field('Название правила'), 'Моё расписание');
        await tester.enterText(_field('Начало окна (ЧЧ:ММ)'), '99:99');
        await _submit(tester);
        await _error(tester, 'Начало окна должно быть в формате ЧЧ:ММ');
        await tester.enterText(_field('Начало окна (ЧЧ:ММ)'), '23:00');
        await tester.enterText(_field('Конец окна (ЧЧ:ММ)'), 'xx');
        await _submit(tester);
        await _error(tester, 'Конец окна должен быть в формате ЧЧ:ММ');
        await tester.enterText(_field('Конец окна (ЧЧ:ММ)'), '07:00');
        await _tap(tester, find.text('Пн'));
        await _tap(tester, find.text('Пн'));
        await _submit(tester);
        await _waitClosed(tester);
        expect(
          find.textContaining('Правило «Моё расписание» создано'),
          findsOneWidget,
        );

        // 2. Сеть.
        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Сеть');
        await _submit(tester);
        await _error(
          tester,
          'Укажите маску SSID или включите «Только доверенные сети»',
        );
        await tester.enterText(
          _field('Маска SSID (пусто — любая сеть)'),
          'Office*',
        );
        await _selKey(tester, 'rule-network-type', 'Wi-Fi');
        await _submit(tester);
        await _waitClosed(tester);

        // 3. Фильтр файлов.
        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Фильтр файлов');
        await _submit(tester);
        await _error(tester, 'Задайте хотя бы одно условие фильтра файлов');
        await _selDropdown(tester, 'Категория', 'Видео');
        await tester.enterText(
          _field('Маска имени или пути (*.tmp, videos/*)'),
          'videos/*',
        );
        await tester.enterText(_field('Размер от, МБ'), '100');
        await tester.enterText(_field('Размер до, МБ'), '10');
        await _submit(tester);
        await _error(tester, 'Минимальный размер больше максимального');
        await tester.enterText(_field('Размер до, МБ'), '500');
        await _submit(tester);
        await _waitClosed(tester);

        // 4. Cron.
        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Cron-расписание');
        await tester.enterText(_field('Cron-выражение (5 полей)'), '* * *');
        await _submit(tester);
        expect(find.text('Новое правило автоматизации'), findsOneWidget);
        await tester.enterText(
          _field('Cron-выражение (5 полей)'),
          '*/5 * * * *',
        );
        await _submit(tester);
        await _waitClosed(tester);

        // 5. Наступление времени.
        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Наступление времени');
        await tester.enterText(_field('Время срабатывания (ЧЧ:ММ)'), '99:00');
        await _submit(tester);
        await _error(tester, 'Время срабатывания должно быть в формате ЧЧ:ММ');
        await tester.enterText(_field('Время срабатывания (ЧЧ:ММ)'), '09:00');
        for (final day in <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс']) {
          await _tap(tester, find.text(day));
        }
        await _submit(tester);
        await _error(tester, 'Не выбран ни один день недели');
        await _tap(tester, find.text('Пн'));
        await _submit(tester);
        await _waitClosed(tester);

        // 6. Геозона.
        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Геозона');
        await _submit(tester);
        await _error(tester, 'Укажите ID геозоны');
        await tester.enterText(
          _field('ID геозоны (локальная ссылка)'),
          'x' * 140,
        );
        await _submit(tester);
        expect(find.textContaining('слишком длинный'), findsOneWidget);
        await tester.enterText(_field('ID геозоны (локальная ссылка)'), 'home');
        await tester.enterText(_field('Название зоны'), 'Дом');
        await _tap(tester, find.text('Событие входа в зону'));
        await _submit(tester);
        await _waitClosed(tester);

        // 7. Действия: clipboard, chat, findDevice, script, syncNow, cleanup.
        await _open(tester);
        await _selKey(
          tester,
          'rule-action-dropdown',
          'Отправить в буфер обмена',
        );
        await _submit(tester);
        await _error(tester, 'Укажите текст для буфера обмена');
        await tester.enterText(
          _field('Текст для буфера обмена'),
          'clipboard text',
        );
        await _submit(tester);
        await _waitClosed(tester);

        await _open(tester);
        await _selKey(tester, 'rule-action-dropdown', 'Отправить в чат');
        await tester.enterText(_field('Текст сообщения в чат'), 'chat text');
        await tester.enterText(
          _field('Маска устройства-получателя (пусто — активное/первое)'),
          'Pixel*',
        );
        await _submit(tester);
        await _waitClosed(tester);

        await _open(tester);
        await _selKey(tester, 'rule-action-dropdown', 'Найти устройство');
        await tester.enterText(
          _field('Маска устройства-цели (пусто — активное/первое)'),
          'Pixel*',
        );
        await _submit(tester);
        await _waitClosed(tester);

        await _open(tester);
        await _selKey(tester, 'rule-action-dropdown', 'Запустить скрипт');
        await _tap(tester, find.text('Разрешить скрипт'));
        await _error(tester, 'Укажите путь к скрипту');
        await tester.enterText(
          _field('Путь к скрипту (.ps1, .exe, .bat, .cmd)'),
          r'C:\scripts\backup.ps1',
        );
        await tester.enterText(
          _field('Аргументы (через пробел, без оболочки)'),
          '--profile home',
        );
        await _tap(tester, find.text('Разрешить скрипт'));
        await _until(
          tester,
          () =>
              find.text('Разрешить выполнение скрипта?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Разрешить скрипт'));
        await _until(
          tester,
          () =>
              find.text('Разрешить выполнение скрипта?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Разрешить').last);
        await _until(
          tester,
          () => find.textContaining('Скрипт разрешён').evaluate().isNotEmpty,
        );
        await _settle(tester, rounds: 3);
        await _tap(tester, find.text('Отозвать разрешение'));
        await _until(
          tester,
          () =>
              find.text('Отозвать разрешение на скрипт?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отозвать').last);
        await _until(
          tester,
          () =>
              find.textContaining('Разрешение отозвано').evaluate().isNotEmpty,
        );
        await _settle(tester, rounds: 2);
        await _submit(tester);
        await _waitClosed(tester);

        await _open(tester);
        await _selKey(
          tester,
          'rule-action-dropdown',
          'Синхронизировать сейчас',
        );
        await _submit(tester);
        await _waitClosed(tester);

        await _open(tester);
        await _selKey(
          tester,
          'rule-action-dropdown',
          'Очистить временные файлы',
        );
        await _submit(tester);
        await _waitClosed(tester);

        // 8. Условия.
        await _open(tester);
        await _tap(tester, find.byKey(const ValueKey('rule-condition-add')));
        await _tap(tester, find.byKey(const ValueKey('rule-condition-add')));
        final cond0 = find.byKey(const ValueKey('rule-condition-value-0'));
        final cond1 = find.byKey(const ValueKey('rule-condition-value-1'));
        await tester.enterText(cond0, 'abc');
        await _submit(tester);
        await _error(
          tester,
          'Проверьте дополнительное условие: Поле «Заряд батареи»: укажите число',
        );
        final op0 = find.byWidgetPredicate(
          (w) =>
              w is DropdownButtonFormField<RuleConditionOperator> &&
              (w.key as ValueKey<String>?)?.value.startsWith(
                    'rule-condition-op-0-',
                  ) ==
                  true,
        );
        await _tap(tester, op0);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('в списке').last);
        await tester.enterText(cond0, '10, abc');
        await _submit(tester);
        expect(
          find.textContaining('в списке должно быть число'),
          findsOneWidget,
        );
        await tester.enterText(cond0, '10, 20');
        final field1 = find.byWidgetPredicate(
          (w) =>
              w is DropdownButtonFormField<RuleConditionField> &&
              (w.key as ValueKey<String>?)?.value.startsWith(
                    'rule-condition-field-1-',
                  ) ==
                  true,
        );
        await _tap(tester, field1);
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('Зарядка подключена').last);
        await _settle(tester, rounds: 2);
        await tester.enterText(cond1, 'maybe');
        await _submit(tester);
        expect(find.textContaining('укажите «да» или «нет»'), findsOneWidget);
        await tester.enterText(cond1, 'да');
        await _tap(
          tester,
          find.byKey(const ValueKey('rule-condition-combinator')),
        );
        await _settle(tester, rounds: 2);
        await _tap(tester, find.text('ИЛИ (любое условие)').last);
        await _settle(tester, rounds: 2);
        final deleteCond = find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byTooltip('Удалить'),
        );
        await _tap(tester, deleteCond.last);
        await _settle(tester, rounds: 2);
        await _tap(
          tester,
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.byKey(const ValueKey('rule-condition-add')),
          ),
        );
        await _submit(tester);
        await _waitClosed(tester);

        // 9. Webhook + allowlist + кулдаун.
        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Подключение устройства');
        await _selKey(tester, 'rule-action-dropdown', 'HTTP-запрос (webhook)');
        await _until(
          tester,
          () => find
              .byKey(const ValueKey('rule-webhook-url'))
              .evaluate()
              .isNotEmpty,
        );
        await tester.enterText(
          find.byKey(const ValueKey('rule-webhook-url')),
          'https://hooks.example.com/hook',
        );
        await _tap(
          tester,
          find.byKey(const ValueKey('webhook-allowlist-button')),
        );
        await _until(
          tester,
          () => find.text('Разрешённые адреса webhook').evaluate().isNotEmpty,
        );
        await _settle(tester, rounds: 3);
        final originField = find.byKey(
          const ValueKey('webhook-allowlist-input'),
        );
        await tester.enterText(originField, 'http://bad.example');
        await _tap(tester, find.byKey(const ValueKey('webhook-allowlist-add')));
        await _settle(tester, rounds: 2);
        expect(
          find.textContaining('Укажите адрес в формате https://host'),
          findsOneWidget,
        );
        await tester.enterText(originField, 'https://hooks.example.com');
        await _tap(tester, find.byKey(const ValueKey('webhook-allowlist-add')));
        await _settle(tester, rounds: 2);
        await tester.enterText(originField, 'https://hooks.example.com');
        await _tap(tester, find.byKey(const ValueKey('webhook-allowlist-add')));
        await _settle(tester, rounds: 2);
        expect(find.text('Этот адрес уже в списке'), findsOneWidget);
        await _tap(
          tester,
          find
              .descendant(
                of: find.byType(AlertDialog),
                matching: find.byTooltip('Удалить'),
              )
              .last,
        );
        await _until(
          tester,
          () => find.text('Удалить адрес из списка?').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Отмена').last);
        await _settle(tester, rounds: 2);
        await _tap(
          tester,
          find.byKey(const ValueKey('webhook-allowlist-save')),
        );
        await _until(
          tester,
          () => find.text('Разрешённые адреса webhook').evaluate().isEmpty,
        );
        await _settle(tester, rounds: 3);
        await _selKey(tester, 'rule-webhook-method', 'PUT');
        await tester.enterText(
          _field('Текст сообщения (тело HTTP-запроса)'),
          '{"event":"connected"}',
        );
        await tester.enterText(_field('Название правила'), 'Webhook правило');
        await _submit(tester);
        await _waitClosed(tester);
        expect(
          find.textContaining('Правило «Webhook правило» создано'),
          findsOneWidget,
        );

        await _open(tester);
        await _selKey(tester, 'rule-type-dropdown', 'Подключение устройства');
        await tester.enterText(
          _field('Пауза между срабатываниями, сек (0–3600)'),
          '9999',
        );
        await _submit(tester);
        await _error(
          tester,
          'Пауза между срабатываниями должна быть числом от 0 до 3600 секунд',
        );
        await tester.enterText(
          _field('Пауза между срабатываниями, сек (0–3600)'),
          '5',
        );
        await _submit(tester);
        await _waitClosed(tester);
        expect(tester.takeException(), isNull);
      } finally {
        await disposeTestServices(tester, test);
      }
    },
  );

  testWidgets('AutomationRulesSection: ошибки движка, ревизий и allowlist', (
    tester,
  ) async {
    final test = await createTestServices(tester, isAndroid: true);
    try {
      final stub = _StubRulesEngine(db: test.services.db);
      await _pumpSection(tester, test, engine: stub);
      await _until(
        tester,
        () => find.text('Активные правила (1)').evaluate().isNotEmpty,
      );
      await _tap(tester, find.byType(Switch).first);
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось изменить правило'),
        findsOneWidget,
      );
      await _tap(tester, find.byTooltip('Удалить').first);
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Не удалось удалить правило'), findsOneWidget);
      await _tap(tester, find.byType(ActionChip).first);
      await _settle(tester, rounds: 3);
      expect(find.textContaining('Не удалось добавить шаблон'), findsOneWidget);
      await _tap(tester, find.text('Очистить историю'));
      await _until(
        tester,
        () => find.text('Очистить историю срабатываний?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Очистить').last);
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось очистить историю'),
        findsOneWidget,
      );

      await _tap(tester, find.byKey(const ValueKey('rule-revisions-button')));
      await _until(
        tester,
        () => find.text('История версий').evaluate().isNotEmpty,
      );
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось загрузить историю версий'),
        findsOneWidget,
      );
      stub.failList = false;
      await _tap(tester, find.text('Повторить'));
      await _settle(tester, rounds: 3);
      await _tap(tester, find.text('Восстановить').first);
      await _until(
        tester,
        () => find
            .text('Восстановить правила из этой версии?')
            .evaluate()
            .isNotEmpty,
      );
      await tester.tap(find.text('Восстановить').last);
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось восстановить версию'),
        findsOneWidget,
      );
      await tester.tap(find.text('Закрыть').last);
      await _settle(tester, rounds: 2);

      await _open(tester);
      await _selKey(tester, 'rule-type-dropdown', 'Подключение устройства');
      await _selKey(tester, 'rule-action-dropdown', 'HTTP-запрос (webhook)');
      await _until(
        tester,
        () => find
            .byKey(const ValueKey('rule-webhook-url'))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        find.text('Не удалось загрузить список разрешённых адресов webhook'),
        findsWidgets,
      );
      await _tap(tester, find.byKey(const ValueKey('webhook-allowlist-retry')));
      await _settle(tester, rounds: 3);
      await _tap(
        tester,
        find.byKey(const ValueKey('webhook-allowlist-button')),
      );
      await _settle(tester, rounds: 3);
      await _submit(tester);
      await _error(
        tester,
        'Не удалось загрузить список разрешённых адресов webhook',
      );
      await _selKey(tester, 'rule-action-dropdown', 'Запустить скрипт');
      await tester.enterText(
        _field('Путь к скрипту (.ps1, .exe, .bat, .cmd)'),
        r'C:\scripts\bad.ps1',
      );
      await _tap(tester, find.text('Разрешить скрипт'));
      await _until(
        tester,
        () => find.text('Разрешить выполнение скрипта?').evaluate().isNotEmpty,
      );
      await tester.tap(find.text('Разрешить').last);
      await _settle(tester, rounds: 3);
      expect(
        find.textContaining('Не удалось изменить разрешение'),
        findsOneWidget,
      );
      await tester.tap(find.text('Отмена').last);
      await _settle(tester, rounds: 2);
      expect(tester.takeException(), isNull);
    } finally {
      await disposeTestServices(tester, test);
    }
  });
}
