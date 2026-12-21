/// Секция настроек «Правила автоматизации» (Rules Engine 2.0):
/// расписания, сетевые условия, ограничения по устройствам и фильтры файлов.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/enums.dart';
import '../../core/rules/rules_engine.dart';
import '../l10n_ui.dart';
import '../providers.dart';

class AutomationRulesSection extends ConsumerStatefulWidget {
  const AutomationRulesSection({super.key});

  @override
  ConsumerState<AutomationRulesSection> createState() =>
      _AutomationRulesSectionState();
}

class _AutomationRulesSectionState extends ConsumerState<AutomationRulesSection> {
  List<AutomationRule> _rules = const <AutomationRule>[];
  bool _loaded = false;
  bool _busy = false;

  RulesEngine get _engine => RulesEngine(
        db: ref.read(appServicesProvider).db,
      );

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final rules = await _engine.loadRules();
    if (!mounted) {
      return;
    }
    setState(() {
      _rules = rules;
      _loaded = true;
    });
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _toggle(AutomationRule rule, bool enabled) async {
    final rules = await _engine.setRuleEnabled(rule.id, enabled);
    if (!mounted) {
      return;
    }
    setState(() => _rules = rules);
  }

  Future<void> _remove(AutomationRule rule) async {
    final rules = await _engine.removeRule(rule.id);
    if (!mounted) {
      return;
    }
    setState(() => _rules = rules);
    _snack('Правило «${rule.name}» удалено.');
  }

  Future<void> _addTemplate(AutomationRule template) async {
    final rules = List<AutomationRule>.of(await _engine.loadRules());
    rules.removeWhere((rule) => rule.id == template.id);
    rules.add(template);
    await _engine.saveRules(rules);
    if (!mounted) {
      return;
    }
    setState(() => _rules = rules);
    _snack('Шаблон «${template.name}» добавлен.');
  }

  Future<void> _openEditor() async {
    if (_busy) {
      return;
    }
    final draft = await showDialog<AutomationRule>(
      context: context,
      builder: (_) => const _RuleEditorDialog(),
    );
    if (draft == null) {
      return;
    }
    _busy = true;
    try {
      final saved = draft.copyWith(id: _engine.newRuleId(draft.type));
      final rules = await _engine.addRule(saved);
      if (!mounted) {
        return;
      }
      setState(() => _rules = rules);
      _snack('Правило «${saved.name}» создано.');
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final templates = _engine.templates();
    final existingIds = _rules.map((rule) => rule.id).toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Icon(Icons.auto_awesome_rounded, size: 20, color: scheme.primary),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Правила автоматизации (Rules Engine 2.0)',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _openEditor,
              icon: const Icon(Icons.add_rounded, size: 18),
              label: const Text('Своё правило'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Правила расписания и сети откладывают только автосинхронизацию (ручная синхронизация работает всегда). '
                  'Правила-фильтры и ограничения по устройствам применяются при приёме манифеста и пропускают подходящие файлы.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  'Активные правила (${_rules.length})',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                if (!_loaded)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_rules.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Правил пока нет. Добавьте готовый шаблон ниже или создайте собственное правило.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  for (final rule in _rules)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      leading: Icon(
                        switch (rule.type) {
                          AutomationRuleType.schedule => Icons.schedule_rounded,
                          AutomationRuleType.network => Icons.wifi_rounded,
                          AutomationRuleType.device => Icons.devices_rounded,
                          AutomationRuleType.filter => Icons.filter_alt_rounded,
                        },
                        color: rule.enabled ? scheme.primary : scheme.outline,
                      ),
                      title: Text(rule.name),
                      subtitle: Text(
                        '${rule.type.label} · ${rule.action.label} · ${rule.conditionLabel}',
                        style: theme.textTheme.bodySmall,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Switch(
                            value: rule.enabled,
                            onChanged: (value) =>
                                unawaited(_toggle(rule, value)),
                          ),
                          IconButton(
                            tooltip: context.tr('Удалить'),
                            onPressed: () => unawaited(_remove(rule)),
                            icon: const Icon(Icons.delete_outline_rounded),
                          ),
                        ],
                      ),
                    ),
                const Divider(height: 24),
                Text(
                  'Готовые шаблоны',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final template in templates)
                      if (!existingIds.contains(template.id))
                        ActionChip(
                          avatar: const Icon(Icons.add_rounded, size: 16),
                          label: Text(template.name),
                          onPressed: () => unawaited(_addTemplate(template)),
                        ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _RuleEditorDialog extends StatefulWidget {
  const _RuleEditorDialog();

  @override
  State<_RuleEditorDialog> createState() => _RuleEditorDialogState();
}

class _RuleEditorDialogState extends State<_RuleEditorDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _start = TextEditingController(text: '23:00');
  final TextEditingController _end = TextEditingController(text: '07:00');
  final TextEditingController _ssid = TextEditingController();
  final TextEditingController _device = TextEditingController();
  final TextEditingController _pattern = TextEditingController();
  final TextEditingController _minSize = TextEditingController();
  final TextEditingController _maxSize = TextEditingController();
  AutomationRuleType _type = AutomationRuleType.schedule;
  AutomationRuleAction _action = AutomationRuleAction.pause;
  int _daysMask = 127;
  bool _requireTrusted = false;
  String _platform = '';
  String _category = '';
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _start.dispose();
    _end.dispose();
    _ssid.dispose();
    _device.dispose();
    _pattern.dispose();
    _minSize.dispose();
    _maxSize.dispose();
    super.dispose();
  }

  int? _parseTime(String raw) {
    final parts = raw.trim().split(':');
    if (parts.length != 2) {
      return null;
    }
    final h = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) {
      return null;
    }
    return h * 60 + m;
  }

  bool get _isFilter => _type == AutomationRuleType.filter;

  void _submit() {
    final name = _name.text.trim().isEmpty
        ? '${_type.label}: ${_action.label}'
        : _name.text.trim();
    var startMinute = -1;
    var endMinute = -1;
    if (_type == AutomationRuleType.schedule) {
      final start = _parseTime(_start.text);
      final end = _parseTime(_end.text);
      if (_start.text.trim().isNotEmpty && start == null) {
        setState(() => _error = 'Начало окна должно быть в формате ЧЧ:ММ');
        return;
      }
      if (_end.text.trim().isNotEmpty && end == null) {
        setState(() => _error = 'Конец окна должен быть в формате ЧЧ:ММ');
        return;
      }
      startMinute = start ?? -1;
      endMinute = end ?? -1;
    }
    final action = _isFilter && _action == AutomationRuleAction.pause
        ? AutomationRuleAction.skip
        : _action;
    final minSize = int.tryParse(_minSize.text.trim()) ?? 0;
    final maxSize = int.tryParse(_maxSize.text.trim()) ?? 0;
    if (_type == AutomationRuleType.network &&
        !_requireTrusted &&
        _ssid.text.trim().isEmpty) {
      setState(() => _error =
          'Укажите маску SSID или включите «Только доверенные сети»');
      return;
    }
    if (_type == AutomationRuleType.device &&
        _device.text.trim().isEmpty &&
        _platform.isEmpty) {
      setState(() => _error = 'Укажите маску устройства или платформу');
      return;
    }
    if (_type == AutomationRuleType.filter &&
        _category.isEmpty &&
        _pattern.text.trim().isEmpty &&
        minSize <= 0 &&
        maxSize <= 0) {
      setState(() => _error = 'Задайте хотя бы одно условие фильтра файлов');
      return;
    }
    if (minSize > 0 && maxSize > 0 && minSize > maxSize) {
      setState(() => _error = 'Минимальный размер больше максимального');
      return;
    }
    final rule = AutomationRule(
      id: '',
      name: name,
      type: _type,
      action: action,
      daysMask: _daysMask,
      startMinute: startMinute,
      endMinute: endMinute,
      ssidPattern: _ssid.text.trim(),
      requireTrusted: _requireTrusted,
      devicePattern: _device.text.trim(),
      platform: _platform,
      category: _category,
      pattern: _pattern.text.trim(),
      minSizeMb: minSize,
      maxSizeMb: maxSize,
    );
    Navigator.of(context).pop(rule);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
    return AlertDialog(
      icon: const Icon(Icons.auto_awesome_rounded),
      title: const Text('Новое правило автоматизации'),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                controller: _name,
                decoration: const InputDecoration(
                  labelText: 'Название правила',
                  prefixIcon: Icon(Icons.label_outline_rounded),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: <Widget>[
                  Expanded(
                    child: DropdownButtonFormField<AutomationRuleType>(
                      initialValue: _type,
                      decoration: const InputDecoration(labelText: 'Тип'),
                      items: <DropdownMenuItem<AutomationRuleType>>[
                        for (final type in AutomationRuleType.values)
                          DropdownMenuItem<AutomationRuleType>(
                            value: type,
                            child: Text(type.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }
                        setState(() {
                          _type = value;
                          _action = value == AutomationRuleType.filter
                              ? AutomationRuleAction.skip
                              : AutomationRuleAction.pause;
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<AutomationRuleAction>(
                      initialValue: _isFilter
                          ? (_action == AutomationRuleAction.allow
                              ? AutomationRuleAction.allow
                              : AutomationRuleAction.skip)
                          : _action,
                      decoration: const InputDecoration(labelText: 'Действие'),
                      items: <DropdownMenuItem<AutomationRuleAction>>[
                        for (final action in AutomationRuleAction.values)
                          if (!_isFilter || action != AutomationRuleAction.pause)
                            DropdownMenuItem<AutomationRuleAction>(
                              value: action,
                              child: Text(action.label),
                            ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _action = value);
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              if (_type == AutomationRuleType.schedule) ...<Widget>[
                Text('Дни недели', style: theme.textTheme.bodySmall),
                const SizedBox(height: 4),
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: <Widget>[
                    for (var day = 0; day < 7; day++)
                      FilterChip(
                        label: Text(weekdays[day]),
                        selected: (_daysMask & (1 << day)) != 0,
                        onSelected: (_) => setState(
                          () => _daysMask = _daysMask ^ (1 << day),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _start,
                        decoration: const InputDecoration(
                          labelText: 'Начало окна (ЧЧ:ММ)',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _end,
                        decoration: const InputDecoration(
                          labelText: 'Конец окна (ЧЧ:ММ)',
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Оставьте время пустым, чтобы правило действовало весь день.',
                  style: theme.textTheme.bodySmall,
                ),
              ],
              if (_type == AutomationRuleType.network) ...<Widget>[
                TextField(
                  controller: _ssid,
                  decoration: const InputDecoration(
                    labelText: 'Маска SSID (пусто — любая сеть)',
                    prefixIcon: Icon(Icons.wifi_rounded),
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Только доверенные сети'),
                  value: _requireTrusted,
                  onChanged: (value) => setState(() => _requireTrusted = value),
                ),
              ],
              if (_type == AutomationRuleType.device) ...<Widget>[
                TextField(
                  controller: _device,
                  decoration: const InputDecoration(
                    labelText: 'Маска имени устройства (пусто — любое)',
                    prefixIcon: Icon(Icons.devices_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  initialValue: _platform,
                  decoration: const InputDecoration(labelText: 'Платформа'),
                  items: const <DropdownMenuItem<String>>[
                    DropdownMenuItem<String>(value: '', child: Text('Любая')),
                    DropdownMenuItem<String>(
                      value: 'android',
                      child: Text('Android'),
                    ),
                    DropdownMenuItem<String>(
                      value: 'windows',
                      child: Text('Windows'),
                    ),
                  ],
                  onChanged: (value) =>
                      setState(() => _platform = value ?? ''),
                ),
              ],
              if (_type == AutomationRuleType.filter) ...<Widget>[
                DropdownButtonFormField<String>(
                  initialValue: _category,
                  decoration: const InputDecoration(labelText: 'Категория'),
                  items: <DropdownMenuItem<String>>[
                    const DropdownMenuItem<String>(
                      value: '',
                      child: Text('Любая'),
                    ),
                    for (final category in FileCategory.values)
                      if (category.isFileCategory)
                        DropdownMenuItem<String>(
                          value: category.name,
                          child: Text(category.label),
                        ),
                  ],
                  onChanged: (value) =>
                      setState(() => _category = value ?? ''),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: _pattern,
                  decoration: const InputDecoration(
                    labelText: 'Маска имени или пути (*.tmp, videos/*)',
                    prefixIcon: Icon(Icons.filter_alt_outlined),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _minSize,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Размер от, МБ',
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _maxSize,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Размер до, МБ',
                        ),
                      ),
                    ),
                  ],
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 10),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _submit,
          child: const Text('Сохранить правило'),
        ),
      ],
    );
  }
}
