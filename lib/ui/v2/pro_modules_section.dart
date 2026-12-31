/// Раздел «Экосистема ПРО» LAN Sync v2.0: 7 модулей
/// (Screen Recall, Meeting Scribe, KVM, Continuity Clipboard, Visual RPA,
/// Trip Guard, Self-Updater) и общий Panic Lock.
library;

import 'dart:async';

import '../../core/updates/update_service.dart' show AppVersion;
import '../../v2/pro/pro_modules.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class ProModulesSection extends StatefulWidget {
  const ProModulesSection({super.key, required this.services});

  final V2Services services;

  @override
  State<ProModulesSection> createState() => _ProModulesSectionState();
}

class _ProModulesSectionState extends State<ProModulesSection> {
  bool _panicBusy = false;
  String? _panicError;

  ProModulesController get _controller => widget.services.proModules;

  Future<void> _panicLock() async {
    if (_panicBusy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Включить Panic Lock?',
      message:
          'Все 7 модулей будут немедленно остановлены и очищены (Screen '
          'Recall, история буфера, сессии, задачи), а включение модулей '
          'заблокировано до ручной разблокировки.',
      confirmLabel: 'Panic Lock',
      destructive: true,
      icon: Icons.emergency_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _panicBusy = true;
      _panicError = null;
    });
    try {
      await _controller.panicLock();
      if (!mounted) {
        return;
      }
      setState(() => _panicBusy = false);
      v2Snack(context, 'Panic Lock активирован');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _panicBusy = false;
        _panicError = v2ErrorText(error);
      });
    }
  }

  Future<void> _unlock() async {
    if (_panicBusy) {
      return;
    }
    setState(() {
      _panicBusy = true;
      _panicError = null;
    });
    try {
      await _controller.unlockPanicLock();
      if (!mounted) {
        return;
      }
      setState(() => _panicBusy = false);
      v2Snack(context, 'Panic Lock снят');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _panicBusy = false;
        _panicError = v2ErrorText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final locked = _controller.isPanicLocked;
    final statuses = _controller.statuses();
    final errors = _controller.moduleErrors;
    return SingleChildScrollView(
      key: const Key('v2-pro-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          V2SectionCard(
            icon: Icons.security_rounded,
            title: 'Общий Panic Lock',
            subtitle: 'Экстренная остановка и зачистка всех 7 модулей',
            children: <Widget>[
              if (locked)
                V2InfoBanner(
                  message:
                      'Panic Lock активен: модули остановлены и очищены, '
                      'включение и запись запрещены до разблокировки.',
                  icon: Icons.lock_rounded,
                  color: scheme.error,
                )
              else
                const V2InfoBanner(
                  message:
                      'Panic Lock мгновенно останавливает модули, очищает '
                      'Screen Recall, буфер и активные сессии.',
                  icon: Icons.shield_outlined,
                ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  FilledButton.icon(
                    key: const Key('v2-pro-panic'),
                    onPressed: (locked || _panicBusy)
                        ? null
                        : () => unawaited(_panicLock()),
                    style: FilledButton.styleFrom(
                      backgroundColor: scheme.error,
                      foregroundColor: scheme.onError,
                    ),
                    icon: _panicBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.emergency_outlined, size: 18),
                    label: const Text('Panic Lock'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('v2-pro-unlock'),
                    onPressed: (!locked || _panicBusy)
                        ? null
                        : () => unawaited(_unlock()),
                    icon: const Icon(Icons.lock_open_rounded, size: 18),
                    label: const Text('Разблокировать'),
                  ),
                  V2Pill(
                    label: locked
                        ? context.tr('Panic Lock активен')
                        : context.tr('Panic Lock не активен'),
                    icon: locked ? Icons.lock_rounded : Icons.lock_open_rounded,
                    color: locked ? scheme.error : scheme.primary,
                  ),
                  V2Pill(
                    label:
                        '${context.tr('Включено модулей')}: '
                        '${statuses.where((status) => status.enabled).length} '
                        '${context.tr('из')} ${statuses.length}',
                    icon: Icons.widgets_outlined,
                  ),
                  if (errors.isNotEmpty)
                    V2Pill(
                      label:
                          '${context.tr('Ошибок модулей')}: ${errors.length}',
                      icon: Icons.error_outline_rounded,
                      color: scheme.error,
                    ),
                ],
              ),
              if (_panicError != null) ...<Widget>[
                const SizedBox(height: 8),
                V2ErrorBanner(message: _panicError!),
              ],
            ],
          ),
          for (final id in ProModuleId.values)
            _ProModuleCard(
              key: ValueKey<String>('v2-pro-card-${id.wireName}'),
              services: widget.services,
              id: id,
              status: _controller.statusOf(id),
              onChanged: () {
                if (mounted) {
                  setState(() {});
                }
              },
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Карточка модуля
// ---------------------------------------------------------------------------

class _ProModuleCard extends StatefulWidget {
  const _ProModuleCard({
    super.key,
    required this.services,
    required this.id,
    required this.status,
    required this.onChanged,
  });

  final V2Services services;
  final ProModuleId id;
  final ProModuleStatus status;
  final VoidCallback onChanged;

  @override
  State<_ProModuleCard> createState() => _ProModuleCardState();
}

class _ProModuleCardState extends State<_ProModuleCard> {
  bool _busy = false;
  String? _error;

  Future<void> _toggle(bool value) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.services.proModules.setModuleEnabled(widget.id, value);
      widget.onChanged();
      if (mounted) {
        v2Snack(
          context,
          value
              ? '${context.tr('Модуль включён')}: '
                    '${moduleLabel(context, widget.id)}'
              : '${context.tr('Модуль выключен')}: '
                    '${moduleLabel(context, widget.id)}',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = v2ErrorText(error));
      }
      widget.onChanged();
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = widget.status;
    final locked = widget.services.proModules.isPanicLocked;
    final lastError = status.lastError?.trim();
    return V2SectionCard(
      key: Key('v2-pro-module-${widget.id.wireName}'),
      icon: moduleIcon(widget.id),
      title: moduleLabel(context, widget.id),
      subtitle: moduleDescription(context, widget.id),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          if (_busy)
            const Padding(
              padding: EdgeInsets.only(right: 4),
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          Switch(
            key: Key('v2-pro-toggle-${widget.id.wireName}'),
            value: status.enabled,
            onChanged: (locked || _busy)
                ? null
                : (value) => unawaited(_toggle(value)),
          ),
        ],
      ),
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: _moduleBadgeLabel(context, widget.id),
              icon: Icons.workspace_premium_outlined,
              color: scheme.secondary,
            ),
            V2Pill(
              label: status.enabled
                  ? context.tr('Включён')
                  : context.tr('Выключен'),
              icon: status.enabled
                  ? Icons.toggle_on_outlined
                  : Icons.toggle_off_outlined,
              color: status.enabled ? scheme.primary : scheme.onSurfaceVariant,
            ),
            V2Pill(
              label: status.running
                  ? context.tr('Работает')
                  : context.tr('Остановлен'),
              icon: status.running
                  ? Icons.play_circle_outline_rounded
                  : Icons.stop_circle_outlined,
              color: status.running ? scheme.primary : scheme.onSurfaceVariant,
            ),
            if (status.panicLocked || locked)
              V2Pill(
                label: 'Panic Lock',
                icon: Icons.lock_rounded,
                color: scheme.error,
              ),
          ],
        ),
        if (lastError != null && lastError.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            '${context.tr('Ошибка модуля')}: $lastError',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        if (locked) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            context.tr(
              'Panic Lock активен: включение и запись в модуль запрещены.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        const SizedBox(height: 10),
        _buildControls(context),
      ],
    );
  }

  Widget _buildControls(BuildContext context) {
    final services = widget.services;
    switch (widget.id) {
      case ProModuleId.screenRecall:
        return _ScreenRecallControls(
          services: services,
          onChanged: widget.onChanged,
        );
      case ProModuleId.meetingScribe:
        return _MeetingScribeControls(
          services: services,
          onChanged: widget.onChanged,
        );
      case ProModuleId.kvm:
        return _KvmControls(services: services, onChanged: widget.onChanged);
      case ProModuleId.continuityClipboard:
        return _ClipboardControls(
          services: services,
          onChanged: widget.onChanged,
        );
      case ProModuleId.visualRpa:
        return _VisualRpaControls(
          services: services,
          onChanged: widget.onChanged,
        );
      case ProModuleId.tripGuard:
        return _TripGuardControls(
          services: services,
          onChanged: widget.onChanged,
        );
      case ProModuleId.selfUpdater:
        return _SelfUpdaterControls(
          services: services,
          onChanged: widget.onChanged,
        );
    }
  }
}

// ---------------------------------------------------------------------------
// Screen Recall
// ---------------------------------------------------------------------------

class _ScreenRecallControls extends StatefulWidget {
  const _ScreenRecallControls({
    required this.services,
    required this.onChanged,
  });

  final V2Services services;
  final VoidCallback onChanged;

  @override
  State<_ScreenRecallControls> createState() => _ScreenRecallControlsState();
}

class _ScreenRecallControlsState extends State<_ScreenRecallControls> {
  bool _configBusy = false;
  bool _recordsBusy = false;
  bool _panicBusy = false;
  String? _error;
  List<RecallRecord>? _records;

  ScreenRecallService? get _service {
    final module = widget.services.proModules.modules[ProModuleId.screenRecall];
    return module is ScreenRecallService ? module : null;
  }

  Future<void> _saveConfig({int? intervalSeconds, int? retentionDays}) async {
    if (_configBusy) {
      return;
    }
    final controller = widget.services.proModules;
    setState(() {
      _configBusy = true;
      _error = null;
    });
    try {
      await controller.saveConfig(
        controller.config.copyWith(
          screenRecallIntervalSeconds: intervalSeconds,
          screenRecallRetentionDays: retentionDays,
        ),
      );
      if (!mounted) {
        return;
      }
      setState(() => _configBusy = false);
      widget.onChanged();
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _configBusy = false;
        _error = v2ErrorText(error);
      });
    }
  }

  Future<void> _loadRecords() async {
    final service = _service;
    if (service == null || _recordsBusy) {
      return;
    }
    setState(() {
      _recordsBusy = true;
      _error = null;
    });
    try {
      final records = await service.listRecords();
      if (!mounted) {
        return;
      }
      setState(() {
        _records = records;
        _recordsBusy = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _recordsBusy = false;
        _error = v2ErrorText(error);
      });
    }
  }

  Future<void> _panic() async {
    if (_panicBusy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Screen Recall: Panic Lock?',
      message:
          'Записи экрана будут остановлены и очищены, а модуль заблокирован '
          'до разблокировки общего Panic Lock.',
      confirmLabel: 'Panic Lock',
      destructive: true,
      icon: Icons.emergency_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _panicBusy = true);
    try {
      await widget.services.proModules.panicLock();
      if (!mounted) {
        return;
      }
      setState(() => _panicBusy = false);
      widget.onChanged();
      v2Snack(context, 'Screen Recall: Panic Lock активирован');
    } catch (error) {
      if (mounted) {
        setState(() {
          _panicBusy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = _service;
    if (service == null) {
      return const Text('Модуль Screen Recall не зарегистрирован');
    }
    final controller = widget.services.proModules;
    final config = controller.config;
    final records = _records;
    final totalBytes = records == null
        ? 0
        : records.fold<int>(0, (sum, item) => sum + item.sizeBytes);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label:
                  '${context.tr('Интервал')}: ${service.config.effectiveInterval.inSeconds} ${context.tr('с')}',
              icon: Icons.timer_outlined,
            ),
            V2Pill(
              label:
                  '${context.tr('Хранение')}: ${service.config.effectiveRetentionDays} ${context.tr('дн.')}',
              icon: Icons.event_repeat_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Тиков')}: '
                  '${(service.status()['ticks'] as num?)?.toInt() ?? 0}',
              icon: Icons.speed_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Записей аудита')}: ${service.auditLog.length}',
              icon: Icons.receipt_long_outlined,
            ),
            if (service.isPaused)
              V2Pill(
                label: context.tr('Приостановлен'),
                icon: Icons.pause_circle_outline_rounded,
                color: scheme.tertiary,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Text(
          context.tr('Интервал записи (3–5 с)'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: <Widget>[
            for (final seconds in const <int>[3, 4, 5])
              ChoiceChip(
                key: Key('v2-recall-interval-$seconds'),
                label: Text('$seconds ${context.tr('с')}'),
                selected: config.screenRecallIntervalSeconds == seconds,
                onSelected: _configBusy
                    ? null
                    : (_) => unawaited(_saveConfig(intervalSeconds: seconds)),
              ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          context.tr('Срок хранения (7–14 дней)'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: <Widget>[
            for (final days in const <int>[7, 10, 14])
              ChoiceChip(
                key: Key('v2-recall-retention-$days'),
                label: Text('$days ${context.tr('дн.')}'),
                selected: config.screenRecallRetentionDays == days,
                onSelected: _configBusy
                    ? null
                    : (_) => unawaited(_saveConfig(retentionDays: days)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              key: const Key('v2-recall-load-records'),
              onPressed: _recordsBusy ? null : () => unawaited(_loadRecords()),
              icon: _recordsBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.photo_library_outlined, size: 18),
              label: const Text('Показать записи'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-recall-panic'),
              onPressed: _panicBusy ? null : () => unawaited(_panic()),
              style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
              icon: const Icon(Icons.emergency_outlined, size: 18),
              label: const Text('Panic Lock'),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        if (records != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            '${context.tr('Записей')}: ${records.length} · '
            '${v2FormatBytes(totalBytes)}',
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (records.isEmpty)
            Text(
              context.tr('Записей экрана пока нет'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            for (final record in records.take(5))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  '${v2FormatDateTime(record.capturedAt)} · '
                  '${record.processName} · ${v2FormatBytes(record.sizeBytes)}'
                  '${record.ocrText.trim().isEmpty ? '' : ' · ${record.ocrText.trim()}'}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall,
                ),
              ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Meeting Scribe
// ---------------------------------------------------------------------------

class _MeetingScribeControls extends StatefulWidget {
  const _MeetingScribeControls({
    required this.services,
    required this.onChanged,
  });

  final V2Services services;
  final VoidCallback onChanged;

  @override
  State<_MeetingScribeControls> createState() => _MeetingScribeControlsState();
}

class _MeetingScribeControlsState extends State<_MeetingScribeControls> {
  final TextEditingController _titleController = TextEditingController();
  List<MeetingProtocol> _meetings = const <MeetingProtocol>[];
  MeetingProtocol? _selected;
  bool _busy = false;
  bool _exportBusy = false;
  String? _error;
  String? _info;

  MeetingScribeService? get _service {
    final module =
        widget.services.proModules.modules[ProModuleId.meetingScribe];
    return module is MeetingScribeService ? module : null;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_loadMeetings());
  }

  @override
  void dispose() {
    _titleController.dispose();
    super.dispose();
  }

  Future<void> _loadMeetings() async {
    final service = _service;
    if (service == null) {
      return;
    }
    try {
      final meetings = await service.listMeetings();
      if (!mounted) {
        return;
      }
      setState(() {
        _meetings = meetings;
        _selected ??= meetings.isNotEmpty ? meetings.last : null;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = v2ErrorText(error));
      }
    }
  }

  Future<void> _startMeeting() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final id = await service.startMeeting(
        title: _titleController.text.trim(),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _info = '${context.tr('Встреча начата')}: $id';
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _stopMeeting() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final protocol = await service.stopMeeting();
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _selected = protocol;
        _info = context.tr('Протокол сформирован и сохранён');
      });
      await _loadMeetings();
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
      widget.onChanged();
    }
  }

  Future<void> _export() async {
    final service = _service;
    final protocol = _selected;
    if (service == null || protocol == null || _exportBusy) {
      return;
    }
    setState(() {
      _exportBusy = true;
      _error = null;
      _info = null;
    });
    try {
      final result = await service.exportProtocol(protocol.id);
      if (!mounted) {
        return;
      }
      setState(() {
        _exportBusy = false;
        if (result.ok) {
          _info =
              '${context.tr('Экспортировано')}: ${result.target}'
              '${result.location == null || result.location!.isEmpty ? '' : ' · ${result.location}'}';
        } else {
          _error = result.error ?? context.tr('Ошибка экспорта протокола');
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _exportBusy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = _service;
    if (service == null) {
      return const Text('Модуль Meeting Scribe не зарегистрирован');
    }
    final protocol = _selected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: service.isRecording
                  ? context.tr('Идёт запись встречи')
                  : context.tr('Запись не идёт'),
              icon: service.isRecording
                  ? Icons.fiber_manual_record_rounded
                  : Icons.stop_circle_outlined,
              color: service.isRecording
                  ? scheme.error
                  : scheme.onSurfaceVariant,
            ),
            V2Pill(
              label: 'STT: ${service.sttEngineId}',
              icon: Icons.graphic_eq_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Сохранено встреч')}: ${service.savedMeetingsCount}',
              icon: Icons.folder_copy_outlined,
            ),
            if (service.limitReached)
              V2Pill(
                label: context.tr('Достигнут лимит записи'),
                icon: Icons.warning_amber_rounded,
                color: scheme.tertiary,
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('v2-scribe-title'),
          controller: _titleController,
          enabled: !_busy && !service.isRecording,
          decoration: InputDecoration(
            labelText: context.tr('Название встречи'),
            hintText: context.tr('Например: Планёрка команды'),
            prefixIcon: const Icon(Icons.meeting_room_outlined),
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton.tonalIcon(
              key: const Key('v2-scribe-start'),
              onPressed: (service.isRecording || _busy)
                  ? null
                  : () => unawaited(_startMeeting()),
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.fiber_manual_record_rounded, size: 18),
              label: const Text('Начать встречу'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-scribe-stop'),
              onPressed: (!service.isRecording || _busy)
                  ? null
                  : () => unawaited(_stopMeeting()),
              icon: const Icon(Icons.stop_rounded, size: 18),
              label: const Text('Остановить'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-scribe-export'),
              onPressed: (protocol == null || _exportBusy)
                  ? null
                  : () => unawaited(_export()),
              icon: _exportBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.ios_share_rounded, size: 18),
              label: const Text('Экспорт в DocRadar'),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        if (_info != null) ...<Widget>[
          const SizedBox(height: 6),
          V2InfoBanner(
            message: _info!,
            icon: Icons.check_circle_outline_rounded,
          ),
        ],
        if (_meetings.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            context.tr('Сохранённые встречи'),
            style: theme.textTheme.bodySmall?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          for (final meeting in _meetings.reversed.take(5))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      '${meeting.title} · '
                      '${v2FormatDateTime(meeting.createdAt)} · '
                      '${(meeting.durationMs / 1000).round()} ${context.tr('с')}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  TextButton(
                    key: Key('v2-scribe-open-${meeting.id}'),
                    onPressed: () => setState(() => _selected = meeting),
                    child: const Text('Открыть'),
                  ),
                ],
              ),
            ),
        ],
        if (protocol != null) ...<Widget>[
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  protocol.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '${context.tr('Тезисы')}: ${protocol.theses.length} · '
                  '${context.tr('Задачи')}: ${protocol.tasks.length} · '
                  '${context.tr('Реплик')}: ${protocol.transcript.length}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (protocol.theses.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  for (final thesis in protocol.theses.take(4))
                    Text('• $thesis', style: theme.textTheme.bodySmall),
                ],
                if (protocol.tasks.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    context.tr('Задачи'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  for (final task in protocol.tasks.take(5))
                    Text(
                      '• ${task.text}'
                      '${task.assignee == null || task.assignee!.isEmpty ? '' : ' (${task.assignee})'}'
                      '${task.deadline == null || task.deadline!.isEmpty ? '' : ' — ${task.deadline}'}',
                      style: theme.textTheme.bodySmall,
                    ),
                ],
                if (protocol.transcript.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    context.tr('Транскрипт'),
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  for (final segment in protocol.transcript.take(8))
                    Text(
                      '[${segment.timecode}] ${segment.speaker}: ${segment.text}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                ],
              ],
            ),
          ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// KVM
// ---------------------------------------------------------------------------

class _KvmControls extends StatefulWidget {
  const _KvmControls({required this.services, required this.onChanged});

  final V2Services services;
  final VoidCallback onChanged;

  @override
  State<_KvmControls> createState() => _KvmControlsState();
}

class _KvmControlsState extends State<_KvmControls> {
  bool _busy = false;
  String? _error;

  KvmService? get _service {
    final module = widget.services.proModules.modules[ProModuleId.kvm];
    return module is KvmService ? module : null;
  }

  Future<void> _toggleCurtain() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await service.togglePrivacyCurtain(source: 'ui');
      if (!mounted) {
        return;
      }
      setState(() => _busy = false);
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = _service;
    if (service == null) {
      return const Text('Модуль KVM не зарегистрирован');
    }
    final profile = service.currentProfile;
    final budget = service.config.budget;
    final stages = service.recentStages;
    final last = stages.isEmpty ? null : stages.last;
    final evaluation = last == null ? null : budget.evaluate(last);
    final curtain = service.isCurtainEngaged;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label:
                  '${profile.name} · ${profile.width}×${profile.height}@${profile.fps}',
              icon: Icons.monitor_rounded,
              color: scheme.primary,
            ),
            V2Pill(
              label:
                  '${profile.codec.name.toUpperCase()} · ${profile.encoder} · '
                  '${profile.bitrateKbps} ${context.tr('кбит/с')}',
              icon: Icons.speed_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Бюджет задержки')}: ≤${budget.maxTotalMs} ${context.tr('мс')}',
              icon: Icons.timer_outlined,
            ),
            V2Pill(
              label: curtain
                  ? context.tr('Privacy Curtain опущен')
                  : context.tr('Privacy Curtain поднят'),
              icon: curtain
                  ? Icons.visibility_off_outlined
                  : Icons.visibility_outlined,
              color: curtain ? scheme.error : scheme.onSurfaceVariant,
            ),
            if (evaluation != null)
              V2Pill(
                label:
                    '${context.tr('Последний кадр')}: ${evaluation.totalMs} ${context.tr('мс')}',
                icon: evaluation.withinBudget
                    ? Icons.check_circle_outline_rounded
                    : Icons.warning_amber_rounded,
                color: evaluation.withinBudget ? scheme.primary : scheme.error,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              key: const Key('v2-kvm-curtain'),
              onPressed: _busy ? null : () => unawaited(_toggleCurtain()),
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      curtain
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                      size: 18,
                    ),
              label: Text(
                curtain
                    ? context.tr('Поднять Privacy Curtain')
                    : context.tr('Опустить Privacy Curtain'),
              ),
            ),
            V2Pill(
              label: '${context.tr('Аудит')}: ${service.auditLog.length}',
              icon: Icons.receipt_long_outlined,
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        if (service.auditLog.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          for (final entry in service.auditLog.reversed.take(3))
            Text(
              '${v2FormatTime(entry.at)} · ${entry.action} · ${entry.detail}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ] else
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text(
              context.tr('Сессий KVM пока не было'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Continuity Clipboard
// ---------------------------------------------------------------------------

class _ClipboardControls extends StatelessWidget {
  const _ClipboardControls({required this.services, required this.onChanged});

  final V2Services services;
  final VoidCallback onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final module = services.proModules.modules[ProModuleId.continuityClipboard];
    final service = module is ContinuityClipboardService ? module : null;
    if (service == null) {
      return const Text('Модуль Continuity Clipboard не зарегистрирован');
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: service.isPaused
                  ? context.tr('Синхронизация на паузе')
                  : context.tr('Синхронизация активна'),
              icon: service.isPaused
                  ? Icons.pause_circle_outline_rounded
                  : Icons.sync_rounded,
              color: service.isPaused ? scheme.tertiary : scheme.primary,
            ),
            V2Pill(
              label:
                  '${context.tr('Затирание секретов через')}: '
                  '${service.config.sensitiveTtl.inSeconds} ${context.tr('с')}',
              icon: Icons.timer_outlined,
            ),
            V2Pill(
              label: '${context.tr('Аудит')}: ${service.auditLog.length}',
              icon: Icons.receipt_long_outlined,
            ),
            if (service.hasPendingSensitiveWipe)
              V2Pill(
                label:
                    '${context.tr('Ожидает затирания')}: '
                    '${v2FormatTime(service.pendingSensitiveWipeDueAt)}',
                icon: Icons.cleaning_services_outlined,
                color: scheme.tertiary,
              ),
            if (service.lastError != null &&
                service.lastError!.trim().isNotEmpty)
              V2Pill(
                label: service.lastError!,
                icon: Icons.error_outline_rounded,
                color: scheme.error,
              ),
          ],
        ),
        SwitchListTile(
          key: const Key('v2-clipboard-pause'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Пауза синхронизации буфера'),
          value: service.isPaused,
          onChanged: (value) {
            service.setPaused(value);
            onChanged();
          },
        ),
        const V2InfoBanner(
          message:
              'Фильтр секретов: пароли, банковские карты (Luhn), коды и '
              'seed-фразы не передаются и затираются через заданный TTL. '
              'Шифрованная история последних 200 копирований хранится локально.',
          icon: Icons.shield_outlined,
        ),
        if (service.auditLog.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          for (final entry in service.auditLog.take(5))
            Text(
              '• $entry',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Visual RPA
// ---------------------------------------------------------------------------

class _VisualRpaControls extends StatefulWidget {
  const _VisualRpaControls({required this.services, required this.onChanged});

  final V2Services services;
  final VoidCallback onChanged;

  @override
  State<_VisualRpaControls> createState() => _VisualRpaControlsState();
}

class _VisualRpaControlsState extends State<_VisualRpaControls> {
  final TextEditingController _nameController = TextEditingController();
  bool _busy = false;
  String? _error;
  String? _info;

  VisualRpaService? get _service {
    final module = widget.services.proModules.modules[ProModuleId.visualRpa];
    return module is VisualRpaService ? module : null;
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _startRecording() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await service.startRecording();
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _info = context.tr('Запись сценария начата');
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _stopRecording() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final scenario = await service.stopRecording(
        name: _nameController.text.trim(),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _info =
            '${context.tr('Сценарий записан')}: ${scenario.steps.length} '
            '${context.tr('шагов')}';
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
      widget.onChanged();
    }
  }

  Future<void> _play(RpaScenario scenario) async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Воспроизвести сценарий?',
      message:
          'Visual RPA выполнит ${scenario.steps.length} шаг(ов) на этом ПК '
          '(клики, ввод, горячие клавиши). Kill-Switch прервёт выполнение. '
          'LLM-токены не используются.',
      confirmLabel: 'Воспроизвести',
      icon: Icons.play_circle_outline_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      final result = await service.play(scenario);
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        if (result.success) {
          _info =
              '${context.tr('Сценарий выполнен')}: '
              '${result.stepsExecuted}/${result.stepsTotal} · '
              '${result.durationMs} ${context.tr('мс')}';
        } else {
          _error =
              result.error ??
              (result.cancelled
                  ? context.tr('Воспроизведение отменено')
                  : context.tr('Сценарий завершился с ошибкой'));
        }
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
      widget.onChanged();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = _service;
    if (service == null) {
      return const Text('Модуль Visual RPA не зарегистрирован');
    }
    final scenario = service.lastRecordedScenario;
    final lastResult = service.lastResult;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: service.isRecording
                  ? context.tr('Идёт запись')
                  : (service.isPlaying
                        ? context.tr('Воспроизведение…')
                        : context.tr('Готов')),
              icon: service.isRecording
                  ? Icons.fiber_manual_record_rounded
                  : Icons.mouse_outlined,
              color: service.isRecording ? scheme.error : scheme.primary,
            ),
            V2Pill(
              label: '${context.tr('Токенов LLM')}: ${service.llmTokensUsed}',
              icon: Icons.memory_rounded,
              color: scheme.primary,
            ),
            if (scenario != null)
              V2Pill(
                label:
                    '${scenario.name.isEmpty ? scenario.id : scenario.name} · '
                    '${scenario.steps.length} ${context.tr('шагов')}',
                icon: Icons.account_tree_outlined,
              ),
          ],
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('v2-rpa-name'),
          controller: _nameController,
          enabled: !_busy && !service.isRecording,
          decoration: InputDecoration(
            labelText: context.tr('Название сценария'),
            prefixIcon: const Icon(Icons.label_outline_rounded),
            isDense: true,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            if (!service.isRecording)
              FilledButton.tonalIcon(
                key: const Key('v2-rpa-record'),
                onPressed: (service.isPlaying || _busy)
                    ? null
                    : () => unawaited(_startRecording()),
                icon: const Icon(Icons.fiber_manual_record_rounded, size: 18),
                label: const Text('Записать'),
              )
            else
              OutlinedButton.icon(
                key: const Key('v2-rpa-stop-record'),
                onPressed: _busy ? null : () => unawaited(_stopRecording()),
                icon: const Icon(Icons.stop_rounded, size: 18),
                label: const Text('Остановить запись'),
              ),
            OutlinedButton.icon(
              key: const Key('v2-rpa-play'),
              onPressed:
                  (scenario == null ||
                      service.isRecording ||
                      service.isPlaying ||
                      _busy)
                  ? null
                  : () => unawaited(_play(scenario)),
              icon: const Icon(Icons.play_arrow_rounded, size: 18),
              label: const Text('Воспроизвести последний'),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        if (_info != null) ...<Widget>[
          const SizedBox(height: 6),
          V2InfoBanner(
            message: _info!,
            icon: Icons.check_circle_outline_rounded,
          ),
        ],
        if (lastResult != null) ...<Widget>[
          const SizedBox(height: 8),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              V2Pill(
                label: lastResult.success
                    ? context.tr('Успешно')
                    : context.tr('Ошибка'),
                icon: lastResult.success
                    ? Icons.check_circle_outline_rounded
                    : Icons.error_outline_rounded,
                color: lastResult.success ? scheme.primary : scheme.error,
              ),
              V2Pill(
                label:
                    '${lastResult.stepsExecuted}/${lastResult.stepsTotal} · '
                    '${lastResult.durationMs} ${context.tr('мс')}',
                icon: Icons.speed_rounded,
              ),
              V2Pill(
                label:
                    '${context.tr('Токенов LLM')}: ${lastResult.llmTokensUsed}',
                icon: Icons.memory_rounded,
              ),
              if (lastResult.killSwitchTriggered)
                V2Pill(
                  label: 'Kill-Switch',
                  icon: Icons.emergency_outlined,
                  color: scheme.error,
                ),
            ],
          ),
          if (lastResult.error != null && lastResult.error!.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                lastResult.error!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
        ],
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Trip Guard
// ---------------------------------------------------------------------------

class _TripGuardControls extends StatefulWidget {
  const _TripGuardControls({required this.services, required this.onChanged});

  final V2Services services;
  final VoidCallback onChanged;

  @override
  State<_TripGuardControls> createState() => _TripGuardControlsState();
}

class _TripGuardControlsState extends State<_TripGuardControls> {
  bool _busy = false;
  String? _error;

  TripGuardService? get _service {
    final module = widget.services.proModules.modules[ProModuleId.tripGuard];
    return module is TripGuardService ? module : null;
  }

  Future<void> _poll() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await service.poll();
      if (!mounted) {
        return;
      }
      setState(() => _busy = false);
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _triggerPanic() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Trip Guard: тревога Panic Lock?',
      message:
          'Будет отправлена тревога в #control и выполнен обработчик Panic '
          'Lock (блокировка/зачистка по настройкам системы).',
      confirmLabel: 'Тревога',
      destructive: true,
      icon: Icons.emergency_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await service.triggerPanicLock(reason: 'UI Trip Guard');
      if (!mounted) {
        return;
      }
      setState(() => _busy = false);
      widget.onChanged();
      v2Snack(context, 'Тревога Trip Guard отправлена');
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = _service;
    if (service == null) {
      return const Text('Модуль Trip Guard не зарегистрирован');
    }
    final thresholds = service.config.thresholds;
    final snapshot = service.lastSnapshot;
    final alerts = service.alerts;
    final hotFolders = service.hotFolders;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: service.isArmed
                  ? context.tr('Охрана взведена')
                  : context.tr('Охрана снята'),
              icon: service.isArmed
                  ? Icons.shield_rounded
                  : Icons.shield_outlined,
              color: service.isArmed ? scheme.primary : scheme.onSurfaceVariant,
            ),
            V2Pill(
              label: '${context.tr('Тревог')}: ${alerts.length}',
              icon: Icons.warning_amber_rounded,
              color: alerts.isEmpty ? scheme.onSurfaceVariant : scheme.tertiary,
            ),
            V2Pill(
              label:
                  '${context.tr('Папок hot folders')}: '
                  '${hotFolders?.rules.length ?? 0}',
              icon: Icons.folder_outlined,
            ),
            if (service.controlAlarms.isNotEmpty)
              V2Pill(
                label:
                    '${context.tr('Тревог в #control')}: '
                    '${service.controlAlarms.length}',
                icon: Icons.campaign_outlined,
                color: scheme.error,
              ),
            if (service.lastError != null &&
                service.lastError!.trim().isNotEmpty)
              V2Pill(
                label: service.lastError!,
                icon: Icons.error_outline_rounded,
                color: scheme.error,
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: <Widget>[
            V2Pill(
              label: 'CPU ≤ ${thresholds.cpuTempC.toStringAsFixed(0)} °C',
              icon: Icons.thermostat_outlined,
            ),
            V2Pill(
              label: 'GPU ≤ ${thresholds.gpuTempC.toStringAsFixed(0)} °C',
              icon: Icons.thermostat_outlined,
            ),
            V2Pill(
              label: 'NVMe ≤ ${thresholds.nvmeTempC.toStringAsFixed(0)} °C',
              icon: Icons.thermostat_outlined,
            ),
            V2Pill(
              label:
                  'RAM ≤ ${thresholds.memoryUsedPercent.toStringAsFixed(0)}%',
              icon: Icons.memory_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Диск свободно')} ≥ '
                  '${thresholds.minDiskFreePercent.toStringAsFixed(0)}%',
              icon: Icons.sd_storage_outlined,
            ),
            V2Pill(
              label:
                  '${context.tr('АКБ')} ≥ '
                  '${thresholds.minBatteryPercent.toStringAsFixed(0)}%',
              icon: Icons.battery_std_outlined,
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              key: const Key('v2-trip-poll'),
              onPressed: _busy ? null : () => unawaited(_poll()),
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.sensors_rounded, size: 18),
              label: const Text('Опросить телеметрию'),
            ),
            if (service.isArmed)
              OutlinedButton.icon(
                key: const Key('v2-trip-arm'),
                onPressed: _busy
                    ? null
                    : () {
                        service.disarm();
                        widget.onChanged();
                      },
                icon: const Icon(Icons.shield_outlined, size: 18),
                label: const Text('Снять охрану'),
              )
            else
              FilledButton.tonalIcon(
                key: const Key('v2-trip-arm'),
                onPressed: _busy
                    ? null
                    : () {
                        service.arm();
                        widget.onChanged();
                      },
                icon: const Icon(Icons.shield_rounded, size: 18),
                label: const Text('Взвести охрану'),
              ),
            OutlinedButton.icon(
              key: const Key('v2-trip-panic'),
              onPressed: _busy ? null : () => unawaited(_triggerPanic()),
              style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
              icon: const Icon(Icons.emergency_outlined, size: 18),
              label: const Text('Тревога'),
            ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        const SizedBox(height: 8),
        if (snapshot == null)
          Text(
            context.tr('Телеметрия ещё не опрашивалась'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          )
        else ...<Widget>[
          V2MetaRow(
            label: context.tr('Обновлено'),
            value: v2FormatDateTime(snapshot.timestamp),
          ),
          V2MetaRow(
            label: context.tr('Температуры CPU / GPU / NVMe'),
            value:
                '${_numOrDash(snapshot.cpuTempC)} / '
                '${_numOrDash(snapshot.gpuTempC)} / '
                '${_numOrDash(snapshot.nvmeTempC)} °C',
          ),
          V2MetaRow(
            label: context.tr('Память / диск свободно / АКБ'),
            value:
                '${_numOrDash(snapshot.memoryUsedPercent)}% / '
                '${_numOrDash(snapshot.diskFreePercent)}% / '
                '${_numOrDash(snapshot.batteryPercent)}%',
          ),
          V2MetaRow(
            label: context.tr('SMART NVMe'),
            value: snapshot.smartHealthy == null
                ? '—'
                : (snapshot.smartHealthy!
                      ? context.tr('В норме')
                      : context.tr('Проблема')),
          ),
          if (snapshot.stuckProcesses.isNotEmpty)
            V2MetaRow(
              label: context.tr('Зависшие процессы'),
              value: snapshot.stuckProcesses
                  .take(4)
                  .map((process) => process.name)
                  .join(', '),
            ),
        ],
        if (alerts.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            context.tr('Последние тревоги'),
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          for (final alert in alerts.reversed.take(5))
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Wrap(
                spacing: 6,
                runSpacing: 2,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  V2Pill(
                    label: alert.severity.name,
                    color: switch (alert.severity) {
                      AlertSeverity.critical => scheme.error,
                      AlertSeverity.warning => scheme.tertiary,
                      AlertSeverity.info => scheme.primary,
                    },
                  ),
                  Text(
                    '${alert.message} (${alert.metric}: '
                    '${alert.value.toStringAsFixed(1)} / '
                    '${alert.threshold.toStringAsFixed(1)})',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
        ],
        if (hotFolders != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            context.tr('Hot folders'),
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          if (hotFolders.rules.isEmpty)
            Text(
              context.tr('Правила hot folders не настроены'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            )
          else
            for (final rule in hotFolders.rules.take(5))
              Text(
                '${rule.path} · ${rule.action.name}'
                '${rule.enabled ? '' : ' · ${context.tr('выключено')}'}',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
          for (final result in hotFolders.recentResults.take(3))
            Text(
              '${v2FormatTime(result.at)} · ${result.path} · ${result.status}'
              '${result.error == null ? '' : ' · ${result.error}'}',
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ] else
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              context.tr('Hot folders не подключены в этой сборке'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
      ],
    );
  }

  String _numOrDash(num? value) {
    if (value == null) {
      return '—';
    }
    return value.toStringAsFixed(1);
  }
}

// ---------------------------------------------------------------------------
// Self-Updater
// ---------------------------------------------------------------------------

class _SelfUpdaterControls extends StatefulWidget {
  const _SelfUpdaterControls({required this.services, required this.onChanged});

  final V2Services services;
  final VoidCallback onChanged;

  @override
  State<_SelfUpdaterControls> createState() => _SelfUpdaterControlsState();
}

class _SelfUpdaterControlsState extends State<_SelfUpdaterControls> {
  SelfUpdateChannel? _channel;
  SelfUpdaterState _state = const SelfUpdaterState();
  SelfUpdateCheckResult? _lastCheck;
  SelfUpdateOperationResult? _lastOperation;
  bool _busy = false;
  String? _error;
  String? _info;
  StreamSubscription<SelfUpdaterState>? _stateSubscription;

  SelfUpdaterService? get _service {
    final module = widget.services.proModules.modules[ProModuleId.selfUpdater];
    return module is SelfUpdaterService ? module : null;
  }

  @override
  void initState() {
    super.initState();
    final service = _service;
    if (service != null) {
      _state = service.state;
      _stateSubscription = service.stateStream.listen((state) {
        if (!mounted) {
          return;
        }
        setState(() => _state = state);
      });
      unawaited(_loadChannel());
    }
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    super.dispose();
  }

  Future<void> _loadChannel() async {
    final service = _service;
    if (service == null) {
      return;
    }
    try {
      final channel = await service.currentChannel();
      if (mounted) {
        setState(() => _channel = channel);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = v2ErrorText(error));
      }
    }
  }

  Future<void> _setChannel(SelfUpdateChannel channel) async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
    });
    try {
      await service.setChannel(channel);
      final controller = widget.services.proModules;
      await controller.saveConfig(
        controller.config.copyWith(selfUpdaterChannel: channel.name),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _channel = channel;
        _busy = false;
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _check() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
      _lastCheck = null;
    });
    try {
      final result = await service.checkForUpdate(
        currentVersion: AppVersion.version,
        currentBuild: AppVersion.build,
        deviceId: widget.services.deviceId,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _lastCheck = result;
        _busy = false;
        if (result.status == SelfUpdateCheckStatus.error) {
          _error = result.error ?? result.message;
        }
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _install() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Скачать и установить обновление?',
      message:
          'Приложение проверит GitHub Releases, скачает сборку, проверит '
          'Ed25519-подпись манифеста и SHA-256, атомарно заменит файлы и '
          'перезапустится. При ошибке выполняется откат.',
      confirmLabel: 'Установить',
      destructive: true,
      icon: Icons.system_update_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
      _lastOperation = null;
    });
    try {
      final result = await service.oneClickUpdate(
        currentVersion: AppVersion.version,
        currentBuild: AppVersion.build,
        deviceId: widget.services.deviceId,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _lastOperation = result;
        _busy = false;
        if (result.success) {
          _info = result.message;
        } else {
          _error = result.error ?? result.message;
        }
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _rollback() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Откатить последнее обновление?',
      message:
          'Файлы приложения будут восстановлены из резервной копии '
          'предыдущей версии. Требуется перезапуск приложения.',
      confirmLabel: 'Откатить',
      destructive: true,
      icon: Icons.history_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _info = null;
      _lastOperation = null;
    });
    try {
      final result = await service.rollbackWindows();
      if (!mounted) {
        return;
      }
      setState(() {
        _lastOperation = result;
        _busy = false;
        if (result.success) {
          _info = result.message;
        } else {
          _error = result.error ?? result.message;
        }
      });
      widget.onChanged();
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final service = _service;
    if (service == null) {
      return const Text('Модуль Self-Updater не зарегистрирован');
    }
    final channel = _channel;
    final state = _state;
    final check = _lastCheck;
    final operation = _lastOperation;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label:
                  '${context.tr('Текущая версия')}: v${AppVersion.version} '
                  '(${AppVersion.build})',
              icon: Icons.info_outline_rounded,
            ),
            V2Pill(
              label:
                  '${context.tr('Фаза')}: ${_phaseLabel(context, state.phase)}',
              icon: Icons.sync_rounded,
              color: state.phase == SelfUpdatePhase.error
                  ? scheme.error
                  : scheme.primary,
            ),
            if (state.progress > 0 && state.progress < 1)
              V2Pill(
                label: '${(state.progress * 100).round()}%',
                icon: Icons.downloading_rounded,
                color: scheme.primary,
              ),
            if (service.downloadedBytesCount != null)
              V2Pill(
                label:
                    '${context.tr('Скачано')}: '
                    '${v2FormatBytes(service.downloadedBytesCount!)}',
                icon: Icons.save_alt_rounded,
              ),
          ],
        ),
        if (state.progress > 0 && state.progress < 1) ...<Widget>[
          const SizedBox(height: 6),
          LinearProgressIndicator(value: state.progress.clamp(0.0, 1.0)),
        ],
        if (state.message.trim().isNotEmpty &&
            state.phase != SelfUpdatePhase.idle) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            state.message,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Text(
          context.tr('Канал обновлений'),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 4,
          children: <Widget>[
            ChoiceChip(
              key: const Key('v2-updater-channel-stable'),
              label: const Text('stable'),
              selected: channel == SelfUpdateChannel.stable,
              onSelected: _busy || channel == null
                  ? null
                  : (_) => unawaited(_setChannel(SelfUpdateChannel.stable)),
            ),
            ChoiceChip(
              key: const Key('v2-updater-channel-beta'),
              label: const Text('beta'),
              selected: channel == SelfUpdateChannel.beta,
              onSelected: _busy || channel == null
                  ? null
                  : (_) => unawaited(_setChannel(SelfUpdateChannel.beta)),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            OutlinedButton.icon(
              key: const Key('v2-updater-check'),
              onPressed: _busy ? null : () => unawaited(_check()),
              icon: _busy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Проверить обновление'),
            ),
            FilledButton.tonalIcon(
              key: const Key('v2-updater-install'),
              onPressed: _busy ? null : () => unawaited(_install()),
              icon: const Icon(Icons.system_update_rounded, size: 18),
              label: const Text('Скачать и установить'),
            ),
            if (!widget.services.isAndroid)
              OutlinedButton.icon(
                key: const Key('v2-updater-rollback'),
                onPressed: _busy ? null : () => unawaited(_rollback()),
                style: OutlinedButton.styleFrom(foregroundColor: scheme.error),
                icon: const Icon(Icons.history_rounded, size: 18),
                label: const Text('Откатить обновление'),
              ),
          ],
        ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 6),
          V2ErrorBanner(message: _error!),
        ],
        if (_info != null) ...<Widget>[
          const SizedBox(height: 6),
          V2InfoBanner(
            message: _info!,
            icon: Icons.check_circle_outline_rounded,
          ),
        ],
        if (check != null) ...<Widget>[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              V2Pill(
                label: switch (check.status) {
                  SelfUpdateCheckStatus.available => context.tr(
                    'Доступно обновление',
                  ),
                  SelfUpdateCheckStatus.upToDate => context.tr(
                    'Последняя версия',
                  ),
                  SelfUpdateCheckStatus.rolloutSkipped => context.tr(
                    'Staged rollout',
                  ),
                  SelfUpdateCheckStatus.error => context.tr('Ошибка проверки'),
                },
                icon: switch (check.status) {
                  SelfUpdateCheckStatus.available =>
                    Icons.system_update_alt_rounded,
                  SelfUpdateCheckStatus.upToDate => Icons.verified_outlined,
                  SelfUpdateCheckStatus.rolloutSkipped =>
                    Icons.hourglass_empty_rounded,
                  SelfUpdateCheckStatus.error => Icons.error_outline_rounded,
                },
                color: switch (check.status) {
                  SelfUpdateCheckStatus.available => scheme.primary,
                  SelfUpdateCheckStatus.upToDate => scheme.primary,
                  SelfUpdateCheckStatus.rolloutSkipped => scheme.tertiary,
                  SelfUpdateCheckStatus.error => scheme.error,
                },
              ),
              Text(check.message, style: theme.textTheme.bodySmall),
            ],
          ),
        ],
        if (operation != null) ...<Widget>[
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              V2Pill(
                label: operation.success
                    ? context.tr('Успешно')
                    : context.tr('Ошибка'),
                color: operation.success ? scheme.primary : scheme.error,
              ),
              V2Pill(
                label: _phaseLabel(context, operation.phase),
                icon: Icons.flag_outlined,
              ),
              if (operation.rolledBack)
                V2Pill(
                  label: context.tr('Выполнен откат'),
                  icon: Icons.history_rounded,
                  color: scheme.tertiary,
                ),
              if (operation.restarted)
                V2Pill(
                  label: context.tr('Перезапуск запрошен'),
                  icon: Icons.restart_alt_rounded,
                ),
            ],
          ),
          Text(operation.message, style: theme.textTheme.bodySmall),
        ],
        const SizedBox(height: 6),
        const V2InfoBanner(
          message:
              'Self-Updater проверяет Ed25519-подпись манифеста и SHA-256 '
              'архива/APK, атомарно заменяет файлы и откатывается при ошибке.',
          icon: Icons.verified_outlined,
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Локализованные подписи модулей
// ---------------------------------------------------------------------------

String moduleLabel(BuildContext context, ProModuleId id) {
  switch (id) {
    case ProModuleId.screenRecall:
      return 'Screen Recall';
    case ProModuleId.meetingScribe:
      return 'Meeting Scribe';
    case ProModuleId.kvm:
      return 'KVM';
    case ProModuleId.continuityClipboard:
      return 'Continuity Clipboard';
    case ProModuleId.visualRpa:
      return 'Visual RPA';
    case ProModuleId.tripGuard:
      return 'Trip Guard';
    case ProModuleId.selfUpdater:
      return 'Self-Updater';
  }
}

String _moduleBadgeLabel(BuildContext context, ProModuleId id) {
  switch (id) {
    case ProModuleId.screenRecall:
      return context.tr('Запись экрана');
    case ProModuleId.meetingScribe:
      return context.tr('Встречи');
    case ProModuleId.kvm:
      return context.tr('Удалённый доступ');
    case ProModuleId.continuityClipboard:
      return context.tr('Буфер');
    case ProModuleId.visualRpa:
      return context.tr('RPA');
    case ProModuleId.tripGuard:
      return context.tr('Безопасность');
    case ProModuleId.selfUpdater:
      return context.tr('Обновления');
  }
}

String moduleDescription(BuildContext context, ProModuleId id) {
  switch (id) {
    case ProModuleId.screenRecall:
      return context.tr(
        'Локальная запись экрана с OCR, кольцевым буфером и Panic Lock',
      );
    case ProModuleId.meetingScribe:
      return context.tr(
        'Запись встречи (WASAPI Loopback), транскрипт, протокол и экспорт',
      );
    case ProModuleId.kvm:
      return context.tr(
        'Удалённый рабочий стол через NVENC/iroh с Privacy Curtain',
      );
    case ProModuleId.continuityClipboard:
      return context.tr(
        'E2EE-синхронизация буфера с фильтром секретов и затиранием',
      );
    case ProModuleId.visualRpa:
      return context.tr(
        'Запись и воспроизведение сценариев без LLM (0 токенов)',
      );
    case ProModuleId.tripGuard:
      return context.tr(
        'Телеметрия, тревоги, hot folders и защита от несанкционированного доступа',
      );
    case ProModuleId.selfUpdater:
      return context.tr(
        'Обновления GitHub Releases с Ed25519, атомарной заменой и откатом',
      );
  }
}

IconData moduleIcon(ProModuleId id) {
  switch (id) {
    case ProModuleId.screenRecall:
      return Icons.history_toggle_off_rounded;
    case ProModuleId.meetingScribe:
      return Icons.mic_external_on_outlined;
    case ProModuleId.kvm:
      return Icons.desktop_access_disabled_outlined;
    case ProModuleId.continuityClipboard:
      return Icons.content_paste_rounded;
    case ProModuleId.visualRpa:
      return Icons.smart_button_outlined;
    case ProModuleId.tripGuard:
      return Icons.travel_explore_rounded;
    case ProModuleId.selfUpdater:
      return Icons.system_update_rounded;
  }
}

String _phaseLabel(BuildContext context, SelfUpdatePhase phase) {
  switch (phase) {
    case SelfUpdatePhase.idle:
      return context.tr('Ожидание');
    case SelfUpdatePhase.checking:
      return context.tr('Проверка');
    case SelfUpdatePhase.upToDate:
      return context.tr('Актуально');
    case SelfUpdatePhase.available:
      return context.tr('Доступно');
    case SelfUpdatePhase.downloading:
      return context.tr('Загрузка');
    case SelfUpdatePhase.readyToInstall:
      return context.tr('Готово к установке');
    case SelfUpdatePhase.installing:
      return context.tr('Установка');
    case SelfUpdatePhase.completed:
      return context.tr('Завершено');
    case SelfUpdatePhase.rolledBack:
      return context.tr('Откат выполнен');
    case SelfUpdatePhase.error:
      return context.tr('Ошибка');
  }
}
