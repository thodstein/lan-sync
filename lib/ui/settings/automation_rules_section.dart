/// Секция настроек «Правила автоматизации» (Rules Engine 3.0):
/// расписания, сетевые условия, ограничения по устройствам, фильтры файлов,
/// а также событийные триггеры (подключение устройства, смена сети,
/// завершение синхронизации, cron, событие чата), действия и история.
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/models/enums.dart';
import '../../core/rules/rule_automation_service.dart';
import '../../core/rules/rule_revision_store.dart';
import '../../core/rules/rules_engine.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

const String _webhookAllowlistLoadError =
    'Не удалось загрузить список разрешённых адресов webhook';

bool _isEventType(AutomationRuleType type) =>
    type == AutomationRuleType.deviceConnected ||
    type == AutomationRuleType.networkChanged ||
    type == AutomationRuleType.syncCompleted ||
    type == AutomationRuleType.cron ||
    type == AutomationRuleType.chatEvent ||
    type == AutomationRuleType.charging ||
    type == AutomationRuleType.geofence ||
    type == AutomationRuleType.timeReached;

bool _isLegacyAction(AutomationRuleAction action) =>
    action == AutomationRuleAction.pause ||
    action == AutomationRuleAction.allow ||
    action == AutomationRuleAction.skip;

IconData _ruleTypeIcon(AutomationRuleType type) {
  switch (type) {
    case AutomationRuleType.schedule:
      return Icons.schedule_rounded;
    case AutomationRuleType.network:
      return Icons.wifi_rounded;
    case AutomationRuleType.device:
      return Icons.devices_rounded;
    case AutomationRuleType.filter:
      return Icons.filter_alt_rounded;
    case AutomationRuleType.deviceConnected:
      return Icons.devices_other_rounded;
    case AutomationRuleType.networkChanged:
      return Icons.wifi_tethering_rounded;
    case AutomationRuleType.syncCompleted:
      return Icons.sync_rounded;
    case AutomationRuleType.cron:
      return Icons.alarm_rounded;
    case AutomationRuleType.chatEvent:
      return Icons.chat_bubble_outline_rounded;
    case AutomationRuleType.charging:
      return Icons.battery_charging_full_rounded;
    case AutomationRuleType.geofence:
      return Icons.my_location_rounded;
    case AutomationRuleType.timeReached:
      return Icons.access_time_filled_rounded;
  }
}

String _historyTriggerLabel(String raw) {
  for (final type in AutomationRuleType.values) {
    if (type.name == raw) {
      return type.label;
    }
  }
  return raw.isEmpty ? 'вручную' : raw;
}

String _actionDisplayLabel(AutomationRuleAction action) =>
    action == AutomationRuleAction.webhook ? 'HTTP-запрос' : action.label;

IconData? _ruleActionIcon(AutomationRuleAction action) =>
    action == AutomationRuleAction.webhook ? Icons.webhook_rounded : null;

IconData? _historyActionIcon(String raw) =>
    raw == AutomationRuleAction.webhook.name ? Icons.webhook_rounded : null;

String _historyActionLabel(String raw) {
  for (final action in AutomationRuleAction.values) {
    if (action.name == raw) {
      return _actionDisplayLabel(action);
    }
  }
  return raw;
}

String _historyStatusLabel(String status) {
  switch (status) {
    case 'ok':
      return 'успешно';
    case 'error':
      return 'ошибка';
    case 'skipped':
      return 'пропущено';
    default:
      return status;
  }
}

class AutomationRulesSection extends ConsumerStatefulWidget {
  const AutomationRulesSection({super.key, this.engine});

  /// Внешний/тестовый движок правил; по умолчанию создаётся из БД сервисов.
  final RulesEngine? engine;

  @override
  ConsumerState<AutomationRulesSection> createState() =>
      _AutomationRulesSectionState();
}

class _AutomationRulesSectionState
    extends ConsumerState<AutomationRulesSection> {
  List<AutomationRule> _rules = const <AutomationRule>[];
  List<RuleHistoryEntry> _history = const <RuleHistoryEntry>[];
  bool _loaded = false;
  bool _historyLoaded = false;
  bool _busy = false;

  RulesEngine get _engine =>
      widget.engine ?? ref.read(appServicesProvider).rules;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final rules = await _engine.loadRules();
      final history = await _engine.loadHistory();
      if (!mounted) {
        return;
      }
      setState(() {
        _rules = rules;
        _history = history;
        _loaded = true;
        _historyLoaded = true;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loaded = true;
        _historyLoaded = true;
      });
      _snack('Не удалось загрузить правила автоматизации: $error');
    }
  }

  Future<void> _refreshHistory() async {
    try {
      final history = await _engine.loadHistory();
      if (!mounted) {
        return;
      }
      setState(() {
        _history = history;
        _historyLoaded = true;
      });
    } catch (error) {
      _snack('Не удалось загрузить историю срабатываний: $error');
    }
  }

  Future<void> _clearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_sweep_rounded),
        title: const Text('Очистить историю срабатываний?'),
        content: const Text(
          'Все записи о срабатываниях правил автоматизации будут удалены.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      await _engine.clearHistory();
      await _refreshHistory();
      _snack('История срабатываний очищена.');
    } catch (error) {
      _snack('Не удалось очистить историю: $error');
    }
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
    try {
      final rules = await _engine.setRuleEnabled(rule.id, enabled);
      if (!mounted) {
        return;
      }
      setState(() => _rules = rules);
    } catch (error) {
      _snack('Не удалось изменить правило: $error');
    }
  }

  Future<void> _remove(AutomationRule rule) async {
    try {
      final rules = await _engine.removeRule(rule.id);
      if (!mounted) {
        return;
      }
      setState(() => _rules = rules);
      _snack('Правило «${rule.name}» удалено.');
    } catch (error) {
      _snack('Не удалось удалить правило: $error');
    }
  }

  Future<void> _dryRun(AutomationRule rule) async {
    try {
      final result = await ref
          .read(appServicesProvider)
          .ruleAutomation
          .dryRunRule(rule);
      if (!mounted) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (_) => _RuleDryRunDialog(rule: rule, result: result),
      );
    } catch (error) {
      _snack('Не удалось выполнить проверку правила: $error');
    }
  }

  Future<void> _openRevisions() async {
    final restored = await showDialog<bool>(
      context: context,
      builder: (_) => _RuleRevisionsDialog(engine: _engine),
    );
    if (restored != true || !mounted) {
      return;
    }
    await _reload();
    _snack('Правила восстановлены из выбранной версии.');
  }

  Future<void> _addTemplate(AutomationRule template) async {
    try {
      final rules = List<AutomationRule>.of(await _engine.loadRules());
      rules.removeWhere((rule) => rule.id == template.id);
      rules.add(template);
      await _engine.saveRules(rules);
      if (!mounted) {
        return;
      }
      setState(() => _rules = rules);
      _snack('Шаблон «${template.name}» добавлен.');
    } catch (error) {
      _snack('Не удалось добавить шаблон: $error');
    }
  }

  Future<void> _openEditor() async {
    if (_busy) {
      return;
    }
    final draft = await showDialog<AutomationRule>(
      context: context,
      builder: (_) => _RuleEditorDialog(engine: _engine),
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
    } catch (error) {
      _snack('Не удалось сохранить правило: $error');
    } finally {
      _busy = false;
    }
  }

  String _historySubtitle(RuleHistoryEntry entry) {
    final time = formatDateTime(entry.atLocal);
    final trigger = _historyTriggerLabel(entry.trigger);
    final action = _historyActionLabel(entry.action);
    final status = _historyStatusLabel(entry.status);
    final base = '$time · $trigger · $action · $status';
    if (entry.message.trim().isEmpty) {
      return base;
    }
    return '$base\n${entry.message}';
  }

  Widget _historyTile(ThemeData theme, RuleHistoryEntry entry) {
    final scheme = theme.colorScheme;
    final IconData icon;
    final Color color;
    if (entry.isOk) {
      icon = Icons.check_circle_rounded;
      color = scheme.primary;
    } else if (entry.isError) {
      icon = Icons.error_rounded;
      color = scheme.error;
    } else if (entry.isSkipped) {
      icon = Icons.pause_circle_outline_rounded;
      color = scheme.outline;
    } else {
      icon = Icons.info_outline_rounded;
      color = scheme.outline;
    }
    final title =
        '${entry.ruleName.trim().isEmpty ? entry.ruleId : entry.ruleName} · '
        '${_historyActionLabel(entry.action)}';
    final actionIcon = _historyActionIcon(entry.action);
    return Semantics(
      container: true,
      label: '$title, ${_historyStatusLabel(entry.status)}',
      child: ExcludeSemantics(
        child: ListTile(
          contentPadding: EdgeInsets.zero,
          dense: true,
          leading: Icon(icon, color: color, size: 20),
          title: Row(
            children: <Widget>[
              Flexible(child: Text(title, style: theme.textTheme.bodyMedium)),
              if (actionIcon != null) ...<Widget>[
                const SizedBox(width: 6),
                Icon(actionIcon, size: 16, color: scheme.primary),
              ],
            ],
          ),
          subtitle: Text(
            _historySubtitle(entry),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ),
      ),
    );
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
                'Правила автоматизации (Rules Engine 3.0)',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            IconButton(
              key: const ValueKey<String>('rule-revisions-button'),
              tooltip: context.tr('История версий'),
              onPressed: () => unawaited(_openRevisions()),
              icon: const Icon(Icons.history_rounded),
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
                  'Правила-фильтры и ограничения по устройствам применяются при приёме манифеста и пропускают подходящие файлы. '
                  'Событийные правила выполняют действия при подключении устройства, смене сети, завершении синхронизации, по cron или событию чата.',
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
                        _ruleTypeIcon(rule.type),
                        color: rule.enabled ? scheme.primary : scheme.outline,
                      ),
                      title: Row(
                        children: <Widget>[
                          Flexible(
                            child: Text(
                              rule.name,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          if (_ruleActionIcon(rule.action) != null) ...<Widget>[
                            const SizedBox(width: 6),
                            Icon(
                              _ruleActionIcon(rule.action),
                              size: 16,
                              color: rule.enabled
                                  ? scheme.primary
                                  : scheme.outline,
                              semanticLabel: rule.action.label,
                            ),
                          ],
                        ],
                      ),
                      subtitle: Text(
                        '${rule.type.label} · ${_actionDisplayLabel(rule.action)} · ${rule.conditionLabel}',
                        style: theme.textTheme.bodySmall,
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            tooltip: context.tr('Проверка правила (dry-run)'),
                            onPressed: () => unawaited(_dryRun(rule)),
                            icon: const Icon(Icons.fact_check_outlined),
                          ),
                          Semantics(
                            label: context.tr('Правило ${rule.name}'),
                            child: Switch(
                              value: rule.enabled,
                              onChanged: (value) =>
                                  unawaited(_toggle(rule, value)),
                            ),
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
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Icon(
                      Icons.history_rounded,
                      size: 20,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'История срабатываний (${_history.length})',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: context.tr('Обновить'),
                      onPressed: () => unawaited(_refreshHistory()),
                      icon: const Icon(Icons.refresh_rounded),
                    ),
                  ],
                ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: _history.isEmpty
                        ? null
                        : () => unawaited(_clearHistory()),
                    icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: Text(context.tr('Очистить историю')),
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Журнал последних срабатываний правил (хранится до 100 записей, показаны последние 20).',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                if (!_historyLoaded)
                  const Padding(
                    padding: EdgeInsets.all(8),
                    child: Center(child: CircularProgressIndicator()),
                  )
                else if (_history.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.history_toggle_off_rounded,
                          size: 20,
                          color: scheme.outline,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Срабатываний пока не было.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  )
                else ...<Widget>[
                  for (final entry in _history.take(20))
                    _historyTile(theme, entry),
                  if (_history.length > 20)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Показаны последние 20 из ${_history.length} записей.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _RuleEditorDialog extends StatefulWidget {
  const _RuleEditorDialog({required this.engine});

  final RulesEngine engine;

  @override
  State<_RuleEditorDialog> createState() => _RuleEditorDialogState();
}

class _ConditionDraft {
  _ConditionDraft()
    : field = RuleConditionField.batteryLevel,
      operator = RuleConditionOperator.gte,
      value = TextEditingController(text: '50');

  RuleConditionField field;
  RuleConditionOperator operator;
  final TextEditingController value;

  void dispose() => value.dispose();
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
  final TextEditingController _cron = TextEditingController();
  final TextEditingController _message = TextEditingController();
  final TextEditingController _scriptPath = TextEditingController();
  final TextEditingController _scriptArgs = TextEditingController();
  final TextEditingController _cooldown = TextEditingController(text: '0');
  final TextEditingController _webhookUrl = TextEditingController();
  final TextEditingController _atTime = TextEditingController(text: '09:00');
  final TextEditingController _geofenceZoneId = TextEditingController();
  final TextEditingController _geofenceLabel = TextEditingController();

  AutomationRuleType _type = AutomationRuleType.schedule;
  AutomationRuleAction _action = AutomationRuleAction.pause;
  int _daysMask = 127;
  bool _requireTrusted = false;
  bool _chargingConnected = true;
  bool _geofenceInside = true;
  String _networkType = '';
  final List<_ConditionDraft> _conditions = <_ConditionDraft>[];
  RuleConditionCombinator _conditionCombinator = RuleConditionCombinator.and;
  String _platform = '';
  String _category = '';
  String _chatEventKind = '';
  bool _scriptApproved = false;
  bool _approvalBusy = false;
  String _webhookMethod = 'POST';
  List<String> _webhookAllowlist = const <String>[];
  bool _allowlistLoaded = false;
  String? _allowlistError;
  Future<void>? _allowlistLoadFuture;
  bool _submitting = false;
  String? _error;
  String? _cronError;

  bool get _isWindows => Platform.isWindows;

  @override
  void initState() {
    super.initState();
    unawaited(_refreshApproval());
    unawaited(_refreshAllowlist());
  }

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
    _cron.dispose();
    _message.dispose();
    _scriptPath.dispose();
    _scriptArgs.dispose();
    _cooldown.dispose();
    _webhookUrl.dispose();
    _atTime.dispose();
    _geofenceZoneId.dispose();
    _geofenceLabel.dispose();
    for (final condition in _conditions) {
      condition.dispose();
    }
    super.dispose();
  }

  Future<void> _refreshAllowlist() {
    final inFlight = _allowlistLoadFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _loadAllowlist();
    _allowlistLoadFuture = future;
    unawaited(
      future.whenComplete(() {
        if (identical(_allowlistLoadFuture, future)) {
          _allowlistLoadFuture = null;
        }
      }),
    );
    return future;
  }

  Future<void> _loadAllowlist() async {
    try {
      final list = await widget.engine.loadWebhookAllowlist();
      if (!mounted) {
        return;
      }
      setState(() {
        _webhookAllowlist = List<String>.unmodifiable(list);
        _allowlistLoaded = true;
        _allowlistError = null;
        if (_error == _webhookAllowlistLoadError) {
          _error = null;
        }
      });
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _allowlistLoaded = false;
        _allowlistError = _webhookAllowlistLoadError;
      });
    }
  }

  Future<void> _manageWebhookAllowlist() async {
    if (!_allowlistLoaded) {
      await _refreshAllowlist();
      if (!mounted) {
        return;
      }
      if (!_allowlistLoaded) {
        _setError(_allowlistError ?? _webhookAllowlistLoadError);
        return;
      }
    }
    final updated = await showDialog<List<String>>(
      context: context,
      builder: (_) => _WebhookAllowlistDialog(
        engine: widget.engine,
        initialOrigins: _webhookAllowlist,
        allowlistLoaded: _allowlistLoaded,
      ),
    );
    if (!mounted || updated == null) {
      return;
    }
    setState(() {
      _webhookAllowlist = List<String>.unmodifiable(updated);
      _allowlistLoaded = true;
      _allowlistError = null;
      _error = null;
    });
  }

  Future<void> _refreshApproval() async {
    final path = _scriptPath.text.trim();
    var approved = false;
    if (path.isNotEmpty) {
      try {
        approved = await widget.engine.isScriptApproved(path);
      } catch (_) {
        approved = false;
      }
    }
    if (!mounted || approved == _scriptApproved) {
      return;
    }
    setState(() => _scriptApproved = approved);
  }

  Future<void> _toggleScriptApproval() async {
    if (_approvalBusy) {
      return;
    }
    final path = _scriptPath.text.trim();
    if (path.isEmpty) {
      setState(() => _error = 'Укажите путь к скрипту');
      return;
    }
    final approvedNow = _scriptApproved;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: Icon(
          approvedNow ? Icons.gpp_bad_rounded : Icons.verified_user_rounded,
        ),
        title: Text(
          approvedNow
              ? 'Отозвать разрешение на скрипт?'
              : 'Разрешить выполнение скрипта?',
        ),
        content: Text(
          approvedNow
              ? 'Скрипт больше не сможет запускаться правилами автоматизации.'
              : 'LAN Sync сможет запускать этот файл как внешний процесс без оболочки. '
                    'Разрешайте только скрипты, которым доверяете.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(approvedNow ? 'Отозвать' : 'Разрешить'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    setState(() => _approvalBusy = true);
    try {
      if (approvedNow) {
        await widget.engine.revokeScript(path);
      } else {
        await widget.engine.approveScript(path);
      }
      await _refreshApproval();
      if (!mounted) {
        return;
      }
      setState(() => _error = null);
      ScaffoldMessenger.maybeOf(context)
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              approvedNow ? 'Разрешение отозвано.' : 'Скрипт разрешён.',
            ),
          ),
        );
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось изменить разрешение: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _approvalBusy = false);
      }
    }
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

  void _setError(String message) {
    if (!mounted) {
      return;
    }
    setState(() => _error = message);
  }

  Future<void> _submit() async {
    if (_submitting) {
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    var popped = false;
    try {
      final name = _name.text.trim().isEmpty
          ? '${_type.label}: ${_action.label}'
          : _name.text.trim();
      var startMinute = -1;
      var endMinute = -1;
      if (_type == AutomationRuleType.schedule) {
        final start = _parseTime(_start.text);
        final end = _parseTime(_end.text);
        if (_start.text.trim().isNotEmpty && start == null) {
          _setError('Начало окна должно быть в формате ЧЧ:ММ');
          return;
        }
        if (_end.text.trim().isNotEmpty && end == null) {
          _setError('Конец окна должен быть в формате ЧЧ:ММ');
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
          _ssid.text.trim().isEmpty &&
          _networkType.isEmpty) {
        _setError('Укажите маску SSID или включите «Только доверенные сети»');
        return;
      }
      var atMinute = -1;
      if (_type == AutomationRuleType.timeReached) {
        final parsed = _parseTime(_atTime.text);
        if (parsed == null) {
          _setError('Время срабатывания должно быть в формате ЧЧ:ММ');
          return;
        }
        if ((_daysMask & 127) == 0) {
          _setError('Не выбран ни один день недели');
          return;
        }
        atMinute = parsed;
      }
      GeofenceTrigger? geofence;
      if (_type == AutomationRuleType.geofence) {
        final zoneId = _geofenceZoneId.text.trim();
        if (zoneId.isEmpty) {
          _setError('Укажите ID геозоны');
          return;
        }
        geofence = GeofenceTrigger(
          zoneId: zoneId,
          zoneLabel: _geofenceLabel.text.trim(),
        );
        final zoneError = geofence.validate();
        if (zoneError != null) {
          _setError(zoneError);
          return;
        }
      }
      if (_type == AutomationRuleType.device &&
          _device.text.trim().isEmpty &&
          _platform.isEmpty) {
        _setError('Укажите маску устройства или платформу');
        return;
      }
      if (_type == AutomationRuleType.filter &&
          _category.isEmpty &&
          _pattern.text.trim().isEmpty &&
          minSize <= 0 &&
          maxSize <= 0) {
        _setError('Задайте хотя бы одно условие фильтра файлов');
        return;
      }
      if (minSize > 0 && maxSize > 0 && minSize > maxSize) {
        _setError('Минимальный размер больше максимального');
        return;
      }

      var cronExpression = '';
      if (_type == AutomationRuleType.cron) {
        final rawCron = _cron.text.trim();
        final cronError = CronExpression.validate(rawCron);
        if (cronError != null) {
          setState(() {
            _cronError = cronError;
            _error = null;
          });
          return;
        }
        cronExpression = rawCron;
      }

      var cooldownSeconds = 0;
      var message = '';
      var chatEventKind = '';
      final isEvent = _isEventType(_type);
      if (isEvent) {
        final rawCooldown = _cooldown.text.trim();
        if (rawCooldown.isNotEmpty) {
          final parsed = int.tryParse(rawCooldown);
          if (parsed == null || parsed < 0 || parsed > 3600) {
            _setError(
              'Пауза между срабатываниями должна быть числом от 0 до 3600 секунд',
            );
            return;
          }
          cooldownSeconds = parsed;
        }
        message = _message.text.trim();
        if (_type == AutomationRuleType.chatEvent) {
          chatEventKind = _chatEventKind;
        }
      }

      var scriptPath = '';
      var scriptArgs = '';
      if (action == AutomationRuleAction.runScript) {
        scriptPath = _scriptPath.text.trim();
        if (scriptPath.isEmpty) {
          _setError('Укажите путь к скрипту');
          return;
        }
        scriptArgs = _scriptArgs.text.trim();
      }
      if (action == AutomationRuleAction.sendClipboard &&
          _message.text.trim().isEmpty) {
        _setError('Укажите текст для буфера обмена');
        return;
      }

      var webhookUrl = '';
      var webhookMethod = 'POST';
      if (action == AutomationRuleAction.webhook) {
        if (!isEvent) {
          _setError('Действие webhook доступно только для событийных правил');
          return;
        }
        final methodError = validateWebhookMethod(_webhookMethod);
        if (methodError != null) {
          _setError(methodError);
          return;
        }
        if (!_allowlistLoaded) {
          await _refreshAllowlist();
          if (!mounted) {
            return;
          }
        }
        if (!_allowlistLoaded) {
          _setError(_allowlistError ?? _webhookAllowlistLoadError);
          return;
        }
        final check = validateWebhookUrl(
          _webhookUrl.text,
          allowlist: _webhookAllowlist,
        );
        if (!check.valid) {
          _setError(check.error ?? 'Некорректный URL webhook');
          return;
        }
        webhookUrl = check.normalizedUrl!;
        webhookMethod = normalizeWebhookMethod(_webhookMethod);
      }

      RuleCondition? conditionGroup;
      try {
        conditionGroup = _parseConditions();
      } on FormatException catch (error) {
        _setError('Проверьте дополнительное условие: ${error.message}');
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
        cronExpression: cronExpression,
        message: message,
        scriptPath: scriptPath,
        scriptArgs: scriptArgs,
        cooldownSeconds: cooldownSeconds,
        chatEventKind: chatEventKind,
        webhookUrl: webhookUrl,
        webhookMethod: webhookMethod,
        geofence: geofence,
        geofenceInside: _geofenceInside,
        chargingConnected: _chargingConnected,
        atMinute: atMinute,
        networkType: _networkType,
        conditionGroup: conditionGroup,
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(rule);
      popped = true;
    } finally {
      if (!popped && mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  Widget _buildPlatformField() {
    return DropdownButtonFormField<String>(
      initialValue: _platform,
      decoration: const InputDecoration(labelText: 'Платформа'),
      items: const <DropdownMenuItem<String>>[
        DropdownMenuItem<String>(value: '', child: Text('Любая')),
        DropdownMenuItem<String>(value: 'android', child: Text('Android')),
        DropdownMenuItem<String>(value: 'windows', child: Text('Windows')),
      ],
      onChanged: (value) => setState(() => _platform = value ?? ''),
    );
  }

  Widget _buildDeviceField({required String label}) {
    return TextField(
      controller: _device,
      decoration: InputDecoration(
        labelText: label,
        prefixIcon: const Icon(Icons.devices_rounded),
      ),
    );
  }

  Widget _buildMessageField(String label, String hint) {
    return TextField(
      controller: _message,
      minLines: 1,
      maxLines: 3,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        prefixIcon: const Icon(Icons.notes_rounded),
      ),
    );
  }

  void _addCondition() {
    setState(() {
      _conditions.add(_ConditionDraft());
    });
  }

  void _removeCondition(int index) {
    setState(() {
      _conditions.removeAt(index).dispose();
    });
  }

  RuleCondition? _parseConditions() {
    if (_conditions.isEmpty) {
      return null;
    }
    final leaves = <RuleCondition>[];
    for (final draft in _conditions) {
      final field = draft.field;
      final operator = draft.operator;
      final raw = draft.value.text.trim();
      Object? value;
      switch (field) {
        case RuleConditionField.batteryLevel:
        case RuleConditionField.fileSize:
          if (operator == RuleConditionOperator.inList) {
            final items = raw
                .split(',')
                .map((item) => item.trim())
                .where((item) => item.isNotEmpty)
                .toList(growable: false);
            final parsed = <num>[];
            for (final item in items) {
              final number = num.tryParse(item.replaceAll(',', '.'));
              if (number == null) {
                throw FormatException(
                  'Поле «${field.label}»: в списке должно быть число',
                );
              }
              parsed.add(number);
            }
            value = parsed;
          } else {
            final number = num.tryParse(raw.replaceAll(',', '.'));
            if (number == null) {
              throw FormatException('Поле «${field.label}»: укажите число');
            }
            value = number;
          }
        case RuleConditionField.charging:
        case RuleConditionField.trustedNetwork:
        case RuleConditionField.deviceOnline:
        case RuleConditionField.geofenceInside:
          final normalized = raw.toLowerCase();
          if (normalized == 'да' ||
              normalized == 'true' ||
              normalized == '1' ||
              normalized == 'yes') {
            value = true;
          } else if (normalized == 'нет' ||
              normalized == 'false' ||
              normalized == '0' ||
              normalized == 'no') {
            value = false;
          } else {
            throw FormatException(
              'Поле «${field.label}»: укажите «да» или «нет»',
            );
          }
        case RuleConditionField.ssid:
        case RuleConditionField.peerId:
        case RuleConditionField.fileCategory:
        case RuleConditionField.filePattern:
        case RuleConditionField.timeWindow:
        case RuleConditionField.geofenceZone:
        case RuleConditionField.networkType:
        case RuleConditionField.chatKind:
          if (operator == RuleConditionOperator.inList) {
            value = raw
                .split(',')
                .map((item) => item.trim())
                .where((item) => item.isNotEmpty)
                .toList(growable: false);
          } else {
            value = raw;
          }
      }
      final leaf = RuleCondition.leaf(
        field: field,
        operator: operator,
        value: value,
      );
      final leafError = RuleCondition.validate(leaf);
      if (leafError != null) {
        throw FormatException(leafError);
      }
      leaves.add(leaf);
    }
    if (leaves.length == 1) {
      return leaves.single;
    }
    final group = RuleCondition.group(
      combinator: _conditionCombinator,
      children: leaves,
    );
    final groupError = RuleCondition.validate(group);
    if (groupError != null) {
      throw FormatException(groupError);
    }
    return group;
  }

  String _conditionHint(RuleConditionField field, RuleConditionOperator op) {
    if (op == RuleConditionOperator.inList) {
      return 'значения через запятую';
    }
    switch (field) {
      case RuleConditionField.batteryLevel:
      case RuleConditionField.fileSize:
        return 'число';
      case RuleConditionField.charging:
      case RuleConditionField.trustedNetwork:
      case RuleConditionField.deviceOnline:
      case RuleConditionField.geofenceInside:
        return 'да или нет';
      case RuleConditionField.networkType:
        return 'wifi / mobile / roaming / offline / any';
      case RuleConditionField.ssid:
        return 'Office*';
      case RuleConditionField.peerId:
        return 'Pixel*';
      case RuleConditionField.timeWindow:
        return '09:00-17:00';
      case RuleConditionField.fileCategory:
        return 'videos';
      case RuleConditionField.filePattern:
        return '*.tmp';
      case RuleConditionField.chatKind:
        return 'text / attachment / voice / group';
      case RuleConditionField.geofenceZone:
        return 'home';
    }
  }

  Widget _buildConditionBuilder(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.rule_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Дополнительное условие (предусловие)',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey<String>('rule-condition-add'),
                tooltip: context.tr('Добавить условие'),
                onPressed: _addCondition,
                icon: const Icon(Icons.add_rounded, size: 20),
              ),
            ],
          ),
          if (_conditions.isEmpty)
            Text(
              'Необязательно: условие проверяется перед выполнением действия для любого триггера.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else ...<Widget>[
            const SizedBox(height: 6),
            DropdownButtonFormField<RuleConditionCombinator>(
              key: const ValueKey<String>('rule-condition-combinator'),
              initialValue: _conditionCombinator,
              decoration: InputDecoration(
                labelText: context.tr('Логика условий'),
                prefixIcon: const Icon(Icons.account_tree_outlined),
              ),
              items: <DropdownMenuItem<RuleConditionCombinator>>[
                DropdownMenuItem<RuleConditionCombinator>(
                  value: RuleConditionCombinator.and,
                  child: Text(context.tr('И (все условия)')),
                ),
                DropdownMenuItem<RuleConditionCombinator>(
                  value: RuleConditionCombinator.or,
                  child: Text(context.tr('ИЛИ (любое условие)')),
                ),
              ],
              onChanged: (value) {
                if (value != null) {
                  setState(() => _conditionCombinator = value);
                }
              },
            ),
            for (var i = 0; i < _conditions.length; i++) ...<Widget>[
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    flex: 4,
                    child: DropdownButtonFormField<RuleConditionField>(
                      key: ValueKey<String>(
                        'rule-condition-field-$i-${_conditions[i].field.name}',
                      ),
                      initialValue: _conditions[i].field,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Поле'),
                      items: <DropdownMenuItem<RuleConditionField>>[
                        for (final field in RuleConditionField.values)
                          DropdownMenuItem<RuleConditionField>(
                            value: field,
                            child: Text(field.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }
                        setState(() {
                          final draft = _conditions[i];
                          draft.field = value;
                          final allowed = RuleCondition.allowedOperators(value);
                          if (!allowed.contains(draft.operator)) {
                            draft.operator = allowed.first;
                          }
                          draft.value.text = switch (value) {
                            RuleConditionField.batteryLevel => '50',
                            RuleConditionField.fileSize => '10',
                            RuleConditionField.charging ||
                            RuleConditionField.trustedNetwork ||
                            RuleConditionField.deviceOnline ||
                            RuleConditionField.geofenceInside => 'да',
                            RuleConditionField.networkType => 'wifi',
                            RuleConditionField.ssid => 'Office*',
                            RuleConditionField.peerId => 'Pixel*',
                            RuleConditionField.timeWindow => '09:00-17:00',
                            RuleConditionField.fileCategory => 'videos',
                            RuleConditionField.filePattern => '*.tmp',
                            RuleConditionField.chatKind => 'text',
                            RuleConditionField.geofenceZone => 'home',
                          };
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 3,
                    child: DropdownButtonFormField<RuleConditionOperator>(
                      key: ValueKey<String>(
                        'rule-condition-op-$i-${_conditions[i].field.name}-${_conditions[i].operator.name}',
                      ),
                      initialValue: _conditions[i].operator,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Оператор'),
                      items: <DropdownMenuItem<RuleConditionOperator>>[
                        for (final op in RuleCondition.allowedOperators(
                          _conditions[i].field,
                        ))
                          DropdownMenuItem<RuleConditionOperator>(
                            value: op,
                            child: Text(op.label),
                          ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() => _conditions[i].operator = value);
                        }
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    flex: 5,
                    child: TextField(
                      key: ValueKey<String>('rule-condition-value-$i'),
                      controller: _conditions[i].value,
                      decoration: InputDecoration(
                        labelText: 'Значение',
                        hintText: _conditionHint(
                          _conditions[i].field,
                          _conditions[i].operator,
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: context.tr('Удалить'),
                    onPressed: () => _removeCondition(i),
                    icon: const Icon(Icons.delete_outline_rounded),
                  ),
                ],
              ),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildNetworkTypeField() {
    return DropdownButtonFormField<String>(
      key: const ValueKey<String>('rule-network-type'),
      initialValue: _networkType,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: context.tr('Тип сети'),
        prefixIcon: const Icon(Icons.wifi_rounded),
      ),
      items: <DropdownMenuItem<String>>[
        DropdownMenuItem<String>(value: '', child: Text(context.tr('Любая'))),
        DropdownMenuItem<String>(
          value: 'wifi',
          child: Text(context.tr('Wi-Fi')),
        ),
        DropdownMenuItem<String>(
          value: 'mobile',
          child: Text(context.tr('Мобильная сеть')),
        ),
        DropdownMenuItem<String>(
          value: 'roaming',
          child: Text(context.tr('Роуминг')),
        ),
        DropdownMenuItem<String>(
          value: 'offline',
          child: Text(context.tr('Офлайн')),
        ),
      ],
      onChanged: (value) => setState(() => _networkType = value ?? ''),
    );
  }

  List<Widget> _buildTypeFields(ThemeData theme) {
    final scheme = theme.colorScheme;
    switch (_type) {
      case AutomationRuleType.schedule:
        const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
        return <Widget>[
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
                  onSelected: (_) =>
                      setState(() => _daysMask = _daysMask ^ (1 << day)),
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
        ];
      case AutomationRuleType.network:
        return <Widget>[
          TextField(
            controller: _ssid,
            decoration: const InputDecoration(
              labelText: 'Маска SSID (пусто — любая сеть)',
              prefixIcon: Icon(Icons.wifi_rounded),
            ),
          ),
          const SizedBox(height: 10),
          _buildNetworkTypeField(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Только доверенные сети'),
            value: _requireTrusted,
            onChanged: (value) => setState(() => _requireTrusted = value),
          ),
        ];
      case AutomationRuleType.networkChanged:
        return <Widget>[
          TextField(
            controller: _ssid,
            decoration: const InputDecoration(
              labelText: 'Маска SSID новой сети (пусто — любая сеть)',
              prefixIcon: Icon(Icons.wifi_tethering_rounded),
              hintText: 'Office*',
            ),
          ),
          const SizedBox(height: 10),
          _buildNetworkTypeField(),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Только доверенные сети'),
            value: _requireTrusted,
            onChanged: (value) => setState(() => _requireTrusted = value),
          ),
          const SizedBox(height: 4),
          Text(
            'Правило срабатывает при переходе на сеть, подходящую под маску, тип и доверенность (или на любую другую, если условия пусты).',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ];
      case AutomationRuleType.charging:
        return <Widget>[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Срабатывать при подключении зарядки'),
            subtitle: const Text(
              'Выключено — срабатывание при отключении зарядки.',
            ),
            value: _chargingConnected,
            onChanged: (value) => setState(() => _chargingConnected = value),
          ),
          Text(
            'Состояние зарядки опрашивается локально с заданным интервалом.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ];
      case AutomationRuleType.geofence:
        return <Widget>[
          TextField(
            controller: _geofenceZoneId,
            decoration: const InputDecoration(
              labelText: 'ID геозоны (локальная ссылка)',
              hintText: 'home',
              prefixIcon: Icon(Icons.my_location_rounded),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _geofenceLabel,
            decoration: const InputDecoration(
              labelText: 'Название зоны',
              hintText: 'Дом',
              prefixIcon: Icon(Icons.label_outline_rounded),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Событие входа в зону'),
            subtitle: const Text(
              'Выключено — срабатывание при выходе из зоны.',
            ),
            value: _geofenceInside,
            onChanged: (value) => setState(() => _geofenceInside = value),
          ),
          Text(
            'Координаты не хранятся: проверка выполняется локально провайдером геозон по ID зоны.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ];
      case AutomationRuleType.timeReached:
        const weekdays = <String>['Пн', 'Вт', 'Ср', 'Чт', 'Пт', 'Сб', 'Вс'];
        return <Widget>[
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
                  onSelected: (_) =>
                      setState(() => _daysMask = _daysMask ^ (1 << day)),
                ),
            ],
          ),
          const SizedBox(height: 10),
          TextField(
            controller: _atTime,
            decoration: const InputDecoration(
              labelText: 'Время срабатывания (ЧЧ:ММ)',
              prefixIcon: Icon(Icons.access_time_filled_rounded),
            ),
          ),
          const SizedBox(height: 4),
          Text(
            'Правило срабатывает один раз в день, когда наступает указанное время (пропущенное время догоняется в этот же день).',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ];
      case AutomationRuleType.device:
        return <Widget>[
          _buildDeviceField(label: 'Маска имени устройства (пусто — любое)'),
          const SizedBox(height: 10),
          _buildPlatformField(),
        ];
      case AutomationRuleType.deviceConnected:
        return <Widget>[
          _buildDeviceField(
            label: 'Маска имени или ID устройства (пусто — любое)',
          ),
          const SizedBox(height: 10),
          _buildPlatformField(),
          const SizedBox(height: 4),
          Text(
            'Для действия поиска/сообщения эта же маска используется как цель, если устройство не передано событием.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ];
      case AutomationRuleType.syncCompleted:
        return <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.sync_rounded, size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Правило срабатывает при переходе синхронизации из активного состояния в ожидание.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ];
      case AutomationRuleType.cron:
        return <Widget>[
          TextField(
            controller: _cron,
            decoration: InputDecoration(
              labelText: 'Cron-выражение (5 полей)',
              hintText: '*/15 9-17 * * 1-5',
              prefixIcon: const Icon(Icons.alarm_rounded),
              errorText: _cronError,
            ),
            onChanged: (value) {
              if (_cronError == null) {
                return;
              }
              setState(() => _cronError = CronExpression.validate(value));
            },
          ),
          const SizedBox(height: 4),
          Text(
            'Минута (0–59), час (0–23), день месяца (1–31), месяц (1–12), день недели (0–7, 0 и 7 — воскресенье). Поддерживаются *, списки, диапазоны и шаги.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ];
      case AutomationRuleType.chatEvent:
        return <Widget>[
          DropdownButtonFormField<String>(
            initialValue: _chatEventKind,
            decoration: const InputDecoration(labelText: 'Событие чата'),
            items: const <DropdownMenuItem<String>>[
              DropdownMenuItem<String>(
                value: '',
                child: Text('Любое входящее сообщение'),
              ),
              DropdownMenuItem<String>(
                value: 'text',
                child: Text('Текстовое сообщение'),
              ),
              DropdownMenuItem<String>(
                value: 'attachment',
                child: Text('Вложение'),
              ),
              DropdownMenuItem<String>(
                value: 'voice',
                child: Text('Голосовое сообщение'),
              ),
              DropdownMenuItem<String>(
                value: 'group',
                child: Text('Сообщение в группе'),
              ),
            ],
            onChanged: (value) => setState(() => _chatEventKind = value ?? ''),
          ),
          const SizedBox(height: 10),
          _buildDeviceField(
            label: 'Маска отправителя (имя или ID, пусто — любой)',
          ),
        ];
      case AutomationRuleType.filter:
        return <Widget>[
          DropdownButtonFormField<String>(
            initialValue: _category,
            decoration: const InputDecoration(labelText: 'Категория'),
            items: <DropdownMenuItem<String>>[
              const DropdownMenuItem<String>(value: '', child: Text('Любая')),
              for (final category in FileCategory.values)
                if (category.isFileCategory)
                  DropdownMenuItem<String>(
                    value: category.name,
                    child: Text(category.label),
                  ),
            ],
            onChanged: (value) => setState(() => _category = value ?? ''),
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
                  decoration: const InputDecoration(labelText: 'Размер от, МБ'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _maxSize,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Размер до, МБ'),
                ),
              ),
            ],
          ),
        ];
    }
  }

  Widget _buildWebhookFields(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        TextField(
          key: const ValueKey('rule-webhook-url'),
          controller: _webhookUrl,
          keyboardType: TextInputType.url,
          decoration: InputDecoration(
            labelText: context.tr('URL webhook'),
            hintText: context.tr('https://hooks.example.com/...'),
            prefixIcon: const Icon(Icons.link_rounded),
          ),
        ),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          key: const ValueKey('rule-webhook-method'),
          initialValue: _webhookMethod,
          decoration: InputDecoration(
            labelText: context.tr('Метод HTTP'),
            prefixIcon: const Icon(Icons.http_rounded),
          ),
          items: <DropdownMenuItem<String>>[
            DropdownMenuItem<String>(
              value: 'POST',
              child: Text(context.tr('POST')),
            ),
            DropdownMenuItem<String>(
              value: 'PUT',
              child: Text(context.tr('PUT')),
            ),
          ],
          onChanged: (value) {
            if (value != null) {
              setState(() => _webhookMethod = value);
            }
          },
        ),
        const SizedBox(height: 10),
        _buildMessageField(
          context.tr('Текст сообщения (тело HTTP-запроса)'),
          context.tr('Пусто — стандартное сообщение для события'),
        ),
        const SizedBox(height: 10),
        Container(
          width: double.infinity,
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const ValueKey('webhook-allowlist-button'),
                  onPressed: () => unawaited(_manageWebhookAllowlist()),
                  icon: const Icon(Icons.security_rounded, size: 18),
                  label: Text(context.tr('Разрешённые адреса webhook')),
                ),
              ),
              const SizedBox(height: 4),
              if (_allowlistError != null) ...<Widget>[
                Text(
                  _allowlistError!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const ValueKey('webhook-allowlist-retry'),
                    onPressed: () => unawaited(_refreshAllowlist()),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: Text(context.tr('Повторить')),
                  ),
                ),
              ] else if (_webhookAllowlist.isEmpty)
                Text(
                  'Список пуст — добавьте домен перед сохранением правила.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  children: <Widget>[
                    for (final origin in _webhookAllowlist)
                      Chip(
                        label: Text(origin),
                        visualDensity: VisualDensity.compact,
                      ),
                  ],
                ),
            ],
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Webhook отправляется только на домены из списка разрешённых адресов (HTTPS, порт 443, без query и fragment). Секреты и заголовки в правиле не хранятся.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget? _buildActionFields(ThemeData theme) {
    final scheme = theme.colorScheme;
    switch (_action) {
      case AutomationRuleAction.webhook:
        return _buildWebhookFields(theme);
      case AutomationRuleAction.pause:
      case AutomationRuleAction.allow:
      case AutomationRuleAction.skip:
        return null;
      case AutomationRuleAction.notify:
        return _buildMessageField(
          'Текст уведомления (пусто — автоматический)',
          'Например: Синхронизация завершена',
        );
      case AutomationRuleAction.sendClipboard:
        return _buildMessageField(
          'Текст для буфера обмена',
          'Текст, который получат устройства',
        );
      case AutomationRuleAction.sendChat:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _buildMessageField(
              'Текст сообщения в чат',
              'Пусто — ответить текстом входящего сообщения (для события чата)',
            ),
            if (_type != AutomationRuleType.deviceConnected &&
                _type != AutomationRuleType.chatEvent) ...<Widget>[
              const SizedBox(height: 10),
              _buildDeviceField(
                label: 'Маска устройства-получателя (пусто — активное/первое)',
              ),
            ],
          ],
        );
      case AutomationRuleAction.findDevice:
        if (_type == AutomationRuleType.deviceConnected ||
            _type == AutomationRuleType.chatEvent) {
          return null;
        }
        return _buildDeviceField(
          label: 'Маска устройства-цели (пусто — активное/первое)',
        );
      case AutomationRuleAction.syncNow:
      case AutomationRuleAction.cleanup:
        return null;
      case AutomationRuleAction.runScript:
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            TextField(
              controller: _scriptPath,
              decoration: const InputDecoration(
                labelText: 'Путь к скрипту (.ps1, .exe, .bat, .cmd)',
                hintText: r'C:\scripts\backup.ps1',
                prefixIcon: Icon(Icons.terminal_rounded),
              ),
              onChanged: (_) => unawaited(_refreshApproval()),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _scriptArgs,
              decoration: const InputDecoration(
                labelText: 'Аргументы (через пробел, без оболочки)',
                hintText: '--profile home "my folder"',
                prefixIcon: Icon(Icons.code_rounded),
              ),
            ),
            const SizedBox(height: 10),
            if (!_isWindows)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Row(
                  children: <Widget>[
                    Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: scheme.onErrorContainer,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Скрипты выполняются только на Windows.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (!_isWindows) const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: _scriptApproved
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: <Widget>[
                  Icon(
                    _scriptApproved
                        ? Icons.verified_user_rounded
                        : Icons.gpp_maybe_rounded,
                    size: 20,
                    color: _scriptApproved
                        ? scheme.onPrimaryContainer
                        : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _scriptApproved
                          ? 'Скрипт разрешён'
                          : 'Скрипт не разрешён',
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: _scriptApproved
                            ? scheme.onPrimaryContainer
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _approvalBusy
                        ? null
                        : () => unawaited(_toggleScriptApproval()),
                    icon: Icon(
                      _scriptApproved
                          ? Icons.lock_outline_rounded
                          : Icons.lock_open_rounded,
                      size: 18,
                    ),
                    label: Text(
                      _scriptApproved
                          ? 'Отозвать разрешение'
                          : 'Разрешить скрипт',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'Скрипт запускается без оболочки только после явного разрешения; аргументы не подставляются в shell.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final action = _isFilter && _action == AutomationRuleAction.pause
        ? AutomationRuleAction.skip
        : _action;
    final actionFields = _buildActionFields(theme);
    final isEvent = _isEventType(_type);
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
                      key: const ValueKey('rule-type-dropdown'),
                      initialValue: _type,
                      isExpanded: true,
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
                          _error = null;
                          _cronError = null;
                          if (value == AutomationRuleType.filter) {
                            if (_action == AutomationRuleAction.pause) {
                              _action = AutomationRuleAction.skip;
                            } else if (_action ==
                                AutomationRuleAction.webhook) {
                              _action = AutomationRuleAction.skip;
                            }
                          } else if (_isEventType(value)) {
                            if (_isLegacyAction(_action)) {
                              _action = AutomationRuleAction.notify;
                            }
                          } else if (!_isLegacyAction(_action)) {
                            _action = AutomationRuleAction.pause;
                          }
                          if (_isEventType(value) &&
                              value != AutomationRuleType.deviceConnected) {
                            _platform = '';
                          }
                          if (value != AutomationRuleType.network &&
                              value != AutomationRuleType.networkChanged) {
                            _networkType = '';
                          }
                        });
                      },
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: DropdownButtonFormField<AutomationRuleAction>(
                      key: const ValueKey('rule-action-dropdown'),
                      initialValue: action,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Действие'),
                      items: <DropdownMenuItem<AutomationRuleAction>>[
                        for (final candidate in AutomationRuleAction.values)
                          if ((candidate != AutomationRuleAction.webhook ||
                                  _isEventType(_type)) &&
                              (!_isFilter ||
                                  candidate != AutomationRuleAction.pause))
                            DropdownMenuItem<AutomationRuleAction>(
                              value: candidate,
                              child: Text(candidate.label),
                            ),
                      ],
                      onChanged: (value) {
                        if (value != null) {
                          setState(() {
                            _action = value;
                            _error = null;
                          });
                          if (value == AutomationRuleAction.runScript) {
                            unawaited(_refreshApproval());
                          }
                        }
                      },
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              ..._buildTypeFields(theme),
              const SizedBox(height: 10),
              _buildConditionBuilder(theme),
              if (isEvent) ...<Widget>[
                const SizedBox(height: 10),
                TextField(
                  controller: _cooldown,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                    labelText: 'Пауза между срабатываниями, сек (0–3600)',
                    prefixIcon: Icon(Icons.hourglass_bottom_rounded),
                  ),
                ),
              ],
              if (actionFields != null) ...<Widget>[
                const SizedBox(height: 10),
                actionFields,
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
          key: const ValueKey('rule-submit'),
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: const Text('Сохранить правило'),
        ),
      ],
    );
  }
}

class _WebhookAllowlistDialog extends StatefulWidget {
  const _WebhookAllowlistDialog({
    required this.engine,
    required this.initialOrigins,
    required this.allowlistLoaded,
  });

  final RulesEngine engine;
  final List<String> initialOrigins;
  final bool allowlistLoaded;

  @override
  State<_WebhookAllowlistDialog> createState() =>
      _WebhookAllowlistDialogState();
}

class _WebhookAllowlistDialogState extends State<_WebhookAllowlistDialog> {
  final TextEditingController _origin = TextEditingController();
  late List<String> _origins;
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _origins = List<String>.of(widget.initialOrigins);
  }

  @override
  void dispose() {
    _origin.dispose();
    super.dispose();
  }

  void _addOrigin() {
    final normalized = RulesEngine.normalizeWebhookOrigin(_origin.text);
    if (normalized == null) {
      setState(() {
        _error = 'Укажите адрес в формате https://host (только HTTPS, порт 443, без пути и параметров)';
      });
      return;
    }
    if (_origins.contains(normalized)) {
      setState(() => _error = 'Этот адрес уже в списке');
      return;
    }
    setState(() {
      _origins = <String>[..._origins, normalized];
      _error = null;
    });
    _origin.clear();
  }

  Future<void> _removeOrigin(String origin) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.delete_outline_rounded),
        title: const Text('Удалить адрес из списка?'),
        content: Text(origin),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _origins = _origins
          .where((item) => item != origin)
          .toList(growable: false);
      _error = null;
    });
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    if (!widget.allowlistLoaded) {
      setState(() => _error = _webhookAllowlistLoadError);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.engine.saveWebhookAllowlist(_origins);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(List<String>.unmodifiable(_origins));
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = 'Не удалось сохранить список разрешённых адресов webhook';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.security_rounded),
      title: const Text('Разрешённые адреса webhook'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Webhook-запросы отправляются только на эти домены. Указывайте origin в виде https://host — без пути, query, fragment и порта (кроме 443).',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (!widget.allowlistLoaded) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  _webhookAllowlistLoadError,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const ValueKey('webhook-allowlist-input'),
                      controller: _origin,
                      keyboardType: TextInputType.url,
                      decoration: InputDecoration(
                        labelText: context.tr('Домен webhook'),
                        hintText: 'https://hooks.example.com',
                        prefixIcon: const Icon(Icons.link_rounded),
                      ),
                      onSubmitted: (_) => _addOrigin(),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: FilledButton.icon(
                      key: const ValueKey('webhook-allowlist-add'),
                      onPressed: _saving ? null : _addOrigin,
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: Text(context.tr('Добавить')),
                    ),
                  ),
                ],
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              if (_origins.isEmpty)
                Text(
                  'Список разрешённых адресов пуст.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                for (final origin in _origins)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      Icons.language_rounded,
                      size: 20,
                      color: scheme.primary,
                    ),
                    title: Text(origin),
                    trailing: IconButton(
                      tooltip: context.tr('Удалить'),
                      onPressed: _saving
                          ? null
                          : () => unawaited(_removeOrigin(origin)),
                      icon: const Icon(Icons.delete_outline_rounded),
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          key: const ValueKey('webhook-allowlist-save'),
          onPressed: (_saving || !widget.allowlistLoaded)
              ? null
              : () => unawaited(_save()),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

class _RuleRevisionsDialog extends StatefulWidget {
  const _RuleRevisionsDialog({required this.engine});

  final RulesEngine engine;

  @override
  State<_RuleRevisionsDialog> createState() => _RuleRevisionsDialogState();
}

class _RuleRevisionsDialogState extends State<_RuleRevisionsDialog> {
  List<RuleRevision> _revisions = const <RuleRevision>[];
  bool _loading = true;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final revisions = await widget.engine.listRevisions();
      if (!mounted) {
        return;
      }
      setState(() {
        _revisions = revisions;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Не удалось загрузить историю версий: $error';
      });
    }
  }

  Future<void> _rollback(RuleRevision revision) async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.restore_rounded),
        title: const Text('Восстановить правила из этой версии?'),
        content: const Text(
          'Текущие правила будут заменены выбранной версией. '
          'Будет создана новая ревизия с пометкой отката.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(context.tr('Отмена')),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(context.tr('Восстановить')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.engine.rollbackRevision(revision.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _error = 'Не удалось восстановить версию: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.history_rounded),
      title: Text(context.tr('История версий')),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Каждое сохранение правил создаёт ревизию с контрольной суммой SHA-256. '
                'Подписанные ревизии (Ed25519) проверяются перед откатом; хранятся последние 50 версий.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              if (_error != null) ...<Widget>[
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
                const SizedBox(height: 4),
                TextButton.icon(
                  onPressed: _busy ? null : () => unawaited(_load()),
                  icon: const Icon(Icons.refresh_rounded, size: 18),
                  label: Text(context.tr('Повторить')),
                ),
              ],
              if (_loading)
                const Padding(
                  padding: EdgeInsets.all(12),
                  child: Center(child: CircularProgressIndicator()),
                )
              else if (_revisions.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    'Сохранённых версий пока нет.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                )
              else
                for (final revision in _revisions)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    leading: Icon(
                      revision.isRollback
                          ? Icons.restore_rounded
                          : Icons.description_outlined,
                      size: 20,
                      color: scheme.primary,
                    ),
                    title: Text(
                      '${formatDateTime(revision.atLocal)} · правил: ${revision.ruleCount}',
                      style: theme.textTheme.bodyMedium,
                    ),
                    subtitle: Text(
                      '${revision.signed ? 'Подписано (Ed25519)' : 'Без подписи'}'
                      '${revision.isRollback ? ' · откат к ${revision.rollbackOf}' : ''}\n'
                      'SHA-256: ${revision.shortSha}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: TextButton.icon(
                      key: ValueKey<String>(
                        'rule-revision-restore-${revision.id}',
                      ),
                      onPressed: _busy
                          ? null
                          : () => unawaited(_rollback(revision)),
                      icon: const Icon(Icons.restore_rounded, size: 18),
                      label: Text(context.tr('Восстановить')),
                    ),
                  ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: Text(context.tr('Закрыть')),
        ),
      ],
    );
  }
}

class _RuleDryRunDialog extends StatelessWidget {
  const _RuleDryRunDialog({required this.rule, required this.result});

  final AutomationRule rule;
  final RuleDryRunResult result;

  Widget _bulletSection(
    ThemeData theme,
    String title,
    List<String> items,
    IconData icon,
    Color color,
  ) {
    if (items.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 6),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(bottom: 5),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(icon, size: 16, color: color),
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(item, style: theme.textTheme.bodySmall)),
                ],
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final statusColor = !result.valid
        ? scheme.error
        : result.wouldTriggerNow == true
        ? scheme.primary
        : scheme.onSurfaceVariant;
    final statusIcon = !result.valid
        ? Icons.error_outline_rounded
        : result.wouldTriggerNow == true
        ? Icons.play_circle_outline_rounded
        : result.wouldTriggerNow == false
        ? Icons.pause_circle_outline_rounded
        : Icons.info_outline_rounded;
    return AlertDialog(
      icon: const Icon(Icons.fact_check_outlined),
      title: const Text('Проверка правила (dry-run)'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Правило',
                style: theme.textTheme.labelMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                rule.name,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${rule.type.label} · ${rule.action.label} · ${rule.conditionLabel}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.35),
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(statusIcon, color: statusColor, size: 20),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            result.statusLabel,
                            style: theme.textTheme.titleSmall?.copyWith(
                              color: statusColor,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            result.summary,
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              _bulletSection(
                theme,
                'Ошибки',
                result.errors,
                Icons.error_outline_rounded,
                scheme.error,
              ),
              _bulletSection(
                theme,
                'Предупреждения',
                result.warnings,
                Icons.warning_amber_rounded,
                scheme.tertiary,
              ),
              _bulletSection(
                theme,
                'Шаги проверки',
                result.steps,
                Icons.check_circle_outline_rounded,
                scheme.primary,
              ),
              const SizedBox(height: 12),
              Text(
                'Dry-run не выполняет действие и не изменяет историю срабатываний.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
