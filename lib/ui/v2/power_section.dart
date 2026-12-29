/// Раздел «Питание ПК» LAN Sync v2.0: диагностика, OneClickPowerSetup,
/// расписания, энергопрофили и журнал (только Windows-ПК).
library;

import 'dart:async';

import '../../v2/power/power_management_service.dart';
import '../../v2/power/power_models.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class PowerSection extends StatefulWidget {
  const PowerSection({super.key, required this.services});

  final V2Services services;

  @override
  State<PowerSection> createState() => _PowerSectionState();
}

class _PowerSectionState extends State<PowerSection> {
  PowerPlatformDiagnostics? _diagnostics;
  bool _diagnosticsLoading = false;
  String? _diagnosticsError;

  List<PowerScheduleSpec> _schedules = const <PowerScheduleSpec>[];
  bool _schedulesLoading = true;
  String? _schedulesError;
  StreamSubscription<List<PowerScheduleSpec>>? _scheduleSubscription;

  PowerProfilesConfig? _profiles;
  bool _profilesLoading = true;
  String? _profilesError;

  bool _setupBusy = false;
  OneClickPowerSetupReport? _setupReport;
  String? _setupError;

  PowerServiceController get _power => widget.services.power;

  @override
  void initState() {
    super.initState();
    if (!widget.services.isWindows) {
      return;
    }
    unawaited(_loadDiagnostics());
    unawaited(_loadProfiles());
    _scheduleSubscription = _power.watchSchedules().listen(
      (schedules) {
        if (!mounted) {
          return;
        }
        setState(() {
          _schedules = schedules;
          _schedulesLoading = false;
          _schedulesError = null;
        });
      },
      onError: (Object error) {
        if (!mounted) {
          return;
        }
        setState(() {
          _schedulesLoading = false;
          _schedulesError = v2ErrorText(error);
        });
      },
    );
  }

  @override
  void dispose() {
    _scheduleSubscription?.cancel();
    super.dispose();
  }

  Future<void> _loadDiagnostics() async {
    if (mounted) {
      setState(() {
        _diagnosticsLoading = true;
        _diagnosticsError = null;
      });
    }
    try {
      final diagnostics = await _power.adapter.getDiagnostics();
      if (!mounted) {
        return;
      }
      setState(() {
        _diagnostics = diagnostics;
        _diagnosticsLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _diagnosticsLoading = false;
        _diagnosticsError = v2ErrorText(error);
      });
    }
  }

  Future<void> _loadProfiles() async {
    if (mounted) {
      setState(() {
        _profilesLoading = true;
        _profilesError = null;
      });
    }
    try {
      final config = await _power.loadProfiles();
      if (!mounted) {
        return;
      }
      setState(() {
        _profiles = config;
        _profilesLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _profilesLoading = false;
        _profilesError = v2ErrorText(error);
      });
    }
  }

  Future<void> _runSetup() async {
    if (_setupBusy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Настроить питание в один клик?',
      message:
          'Будут выполнены шаги: установка и запуск службы Session 0 '
          '(нужны права администратора), включение гибернации S4 '
          '(powercfg /hibernate on), настройка RTCWAKE через PowrProf и '
          'регистрация задачи WakeToRun (ITaskService).',
      confirmLabel: 'Настроить',
      icon: Icons.power_settings_new_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _setupBusy = true;
      _setupError = null;
      _setupReport = null;
    });
    try {
      final report = await _power.runOneClickSetup(consentGranted: true);
      if (!mounted) {
        return;
      }
      setState(() {
        _setupBusy = false;
        _setupReport = report;
        _diagnostics = report.diagnostics;
      });
      if (report.ok) {
        v2Snack(context, 'Настройка питания завершена');
      } else {
        v2Snack(context, 'Настройка питания завершена с ошибками');
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _setupBusy = false;
        _setupError = v2ErrorText(error);
      });
    }
  }

  Future<void> _addOrEditSchedule([PowerScheduleSpec? existing]) async {
    final spec = await showDialog<PowerScheduleSpec>(
      context: context,
      builder: (_) => _ScheduleEditorDialog(initial: existing),
    );
    if (spec == null || !mounted) {
      return;
    }
    try {
      await _power.saveSchedule(spec);
      if (mounted) {
        v2Snack(
          context,
          existing == null
              ? context.tr('Расписание добавлено')
              : context.tr('Расписание обновлено'),
        );
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось сохранить расписание')}: '
          '${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _toggleSchedule(PowerScheduleSpec spec, bool enabled) async {
    try {
      await _power.setScheduleEnabled(spec.id, enabled);
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось изменить расписание')}: '
          '${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _deleteSchedule(PowerScheduleSpec spec) async {
    final confirmed = await v2Confirm(
      context,
      title: 'Удалить расписание?',
      message:
          'Расписание «${spec.name}» будет удалено. Автоматическое '
          'пробуждение и выключение по нему больше выполняться не будет.',
      confirmLabel: 'Удалить',
      destructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _power.deleteSchedule(spec.id);
      if (mounted) {
        v2Snack(context, 'Расписание удалено');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось удалить расписание')}: '
          '${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _setActiveProfile(PowerProfile profile) async {
    try {
      await _power.setActiveProfile(profile);
      await _loadProfiles();
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Активный энергопрофиль')}: '
          '${_profileLabel(context, profile)}',
        );
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось выбрать профиль')}: '
          '${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _editProfile(PowerProfile profile) async {
    final config = _profiles;
    if (config == null) {
      return;
    }
    final settings = config.effectiveFor(profile);
    final next = await showDialog<_ProfileEditResult>(
      context: context,
      builder: (_) => _ProfileEditorDialog(profile: profile, initial: settings),
    );
    if (next == null || !mounted) {
      return;
    }
    final updated = PowerProfileSettings(
      profile: profile,
      maxActiveDurationMinutes: next.maxActiveDurationMinutes,
      batteryGuardPercent: next.batteryGuardPercent,
      defaultPolicyOverride: next.defaultPolicyOverride,
      allowRtcWake: next.allowRtcWake,
    );
    final errors = updated.validate();
    if (errors.isNotEmpty) {
      v2Snack(context, errors.first);
      return;
    }
    try {
      await _power.saveProfiles(
        config.copyWith(
          settings: <PowerProfile, PowerProfileSettings>{
            ...config.settings,
            profile: updated,
          },
        ),
      );
      await _loadProfiles();
      if (mounted) {
        v2Snack(context, 'Профиль сохранён');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось сохранить профиль')}: '
          '${v2ErrorText(error)}',
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.services.isWindows) {
      return SingleChildScrollView(
        key: const Key('v2-power-unavailable'),
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const V2EmptyState(
              icon: Icons.desktop_windows_outlined,
              title: 'Доступно на Windows-ПК',
              subtitle:
                  'Автономное управление питанием (служба Session 0, '
                  'гибернация S4, RTC wake, расписания и энергопрофили) '
                  'работает только на Windows 10/11.',
            ),
            V2SectionCard(
              icon: Icons.power_settings_new_rounded,
              title: 'Что будет доступно на ПК',
              children: <Widget>[
                V2MetaRow(
                  label: context.tr('OneClickPowerSetup'),
                  value: context.tr(
                    'Служба Session 0, гибернация, RTCWAKE, задача WakeToRun',
                  ),
                ),
                V2MetaRow(
                  label: context.tr('Расписания'),
                  value: context.tr(
                    'Cron, интервал или разовое окно; 5–960 минут; '
                    'hibernate / sleep / shutdown',
                  ),
                ),
                V2MetaRow(
                  label: context.tr('Энергопрофили'),
                  value: context.tr('Дом, Работа, Поездка'),
                ),
              ],
            ),
          ],
        ),
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final diagnostics = _diagnostics;
    final profiles = _profiles;
    final journal = _power.journal;
    return SingleChildScrollView(
      key: const Key('v2-power-windows'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const V2InfoBanner(
            message:
                'Тихий wake без дисплея (ES_SYSTEM_REQUIRED, без '
                'ES_DISPLAY_REQUIRED). UserActivityGuard: ввод за последние '
                '10 минут отменяет автовыключение. BatteryGuard: при АКБ ниже '
                'порога профиля задачи замораживаются и выполняется S4.',
            icon: Icons.bedtime_outlined,
          ),
          const SizedBox(height: 10),
          // Диагностика.
          V2SectionCard(
            icon: Icons.monitor_heart_outlined,
            title: 'Диагностика платформы',
            subtitle: 'PowerPlatformRole, ACPI S0/S4, WoWLAN, служба Session 0',
            trailing: IconButton(
              key: const Key('v2-power-diagnostics-refresh'),
              tooltip: context.tr('Обновить'),
              onPressed: _diagnosticsLoading
                  ? null
                  : () => unawaited(_loadDiagnostics()),
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            children: <Widget>[
              if (_diagnosticsLoading && diagnostics == null)
                const V2LoadingState(label: 'Диагностика…')
              else if (_diagnosticsError != null && diagnostics == null)
                V2ErrorState(
                  message: _diagnosticsError!,
                  onRetry: () => unawaited(_loadDiagnostics()),
                )
              else if (diagnostics != null) ...<Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    V2Pill(
                      label:
                          '${context.tr('Роль')}: ${diagnostics.platformRole}',
                      icon: Icons.laptop_windows_outlined,
                    ),
                    V2Pill(
                      label:
                          'ACPI S0 Low Power Idle: '
                          '${_yesNo(context, diagnostics.acpiS0LowPowerIdle)}',
                      icon: Icons.energy_savings_leaf_outlined,
                      color: diagnostics.acpiS0LowPowerIdle
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          'ACPI S4: ${_yesNo(context, diagnostics.acpiS4Supported)}',
                      icon: Icons.bedtime_outlined,
                      color: diagnostics.acpiS4Supported
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          'WoWLAN: ${_yesNo(context, diagnostics.wowLanSupported)}',
                      icon: Icons.wifi_rounded,
                      color: diagnostics.wowLanSupported
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Гибернация')}: '
                          '${_yesNo(context, diagnostics.hibernateEnabled)}',
                      icon: Icons.hotel_outlined,
                      color: diagnostics.hibernateEnabled
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          'RTCWAKE: '
                          '${_yesNo(context, diagnostics.rtcWakeConfigured)}',
                      icon: Icons.alarm_rounded,
                      color: diagnostics.rtcWakeConfigured
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Служба Session 0')}: '
                          '${diagnostics.serviceInstalled ? (diagnostics.serviceRunning ? context.tr('работает') : context.tr('остановлена')) : context.tr('не установлена')}',
                      icon: Icons.settings_suggest_outlined,
                      color: diagnostics.serviceRunning
                          ? scheme.primary
                          : scheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Нативный канал')}: '
                          '${_yesNo(context, diagnostics.methodChannelAvailable)}',
                      icon: Icons.cable_rounded,
                      color: diagnostics.methodChannelAvailable
                          ? scheme.primary
                          : scheme.error,
                    ),
                  ],
                ),
                if (diagnostics.wakeTaskName != null &&
                    diagnostics.wakeTaskName!.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  V2MetaRow(
                    label: context.tr('Wake-задача'),
                    value:
                        '${diagnostics.wakeTaskName} · '
                        '${v2FormatDateTime(diagnostics.wakeTaskAtMs == null ? null : DateTime.fromMillisecondsSinceEpoch(diagnostics.wakeTaskAtMs!))}',
                  ),
                ],
              ],
              if (_diagnosticsError != null && diagnostics != null) ...<Widget>[
                const SizedBox(height: 8),
                V2ErrorBanner(
                  message: _diagnosticsError!,
                  onRetry: () => unawaited(_loadDiagnostics()),
                ),
              ],
            ],
          ),
          // OneClickPowerSetup.
          V2SectionCard(
            icon: Icons.rocket_launch_outlined,
            title: 'OneClickPowerSetup',
            subtitle: 'Идемпотентная настройка службы, S4, RTCWAKE и WakeToRun',
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    key: const Key('v2-power-setup'),
                    onPressed: _setupBusy ? null : () => unawaited(_runSetup()),
                    icon: _setupBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.bolt_rounded, size: 18),
                    label: const Text('Настроить в один клик'),
                  ),
                ],
              ),
              if (_setupError != null) ...<Widget>[
                const SizedBox(height: 8),
                V2ErrorBanner(message: _setupError!),
              ],
              if (_setupReport != null) ...<Widget>[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    V2Pill(
                      label: _setupReport!.ok
                          ? context.tr('Готово')
                          : context.tr('Есть ошибки'),
                      icon: _setupReport!.ok
                          ? Icons.task_alt_rounded
                          : Icons.error_outline_rounded,
                      color: _setupReport!.ok ? scheme.primary : scheme.error,
                    ),
                    if (_setupReport!.alreadyConfigured)
                      V2Pill(
                        label: context.tr('Уже было настроено'),
                        icon: Icons.verified_outlined,
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                for (final step in _setupReport!.steps)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          _stepIcon(step.status),
                          size: 18,
                          color: _stepColor(step.status, scheme),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                _stepTitle(context, step),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                step.message,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ],
          ),
          // Расписания.
          V2SectionCard(
            icon: Icons.schedule_rounded,
            title: 'Расписания',
            subtitle: 'Cron, интервал или разовое окно · 5–960 минут',
            trailing: IconButton(
              key: const Key('v2-power-schedule-add'),
              tooltip: context.tr('Добавить расписание'),
              onPressed: () => unawaited(_addOrEditSchedule()),
              icon: const Icon(Icons.add_alarm_rounded),
            ),
            children: <Widget>[
              if (_schedulesLoading)
                const V2LoadingState(label: 'Загрузка расписаний…')
              else if (_schedulesError != null)
                V2ErrorState(message: _schedulesError!)
              else if (_schedules.isEmpty)
                V2EmptyState(
                  icon: Icons.schedule_outlined,
                  title: 'Расписаний пока нет',
                  subtitle:
                      'Добавьте окно активности: пробуждение по RTC, сессия '
                      'синхронизации и переход в гибернацию/сон/выключение.',
                  actionLabel: 'Добавить расписание',
                  onAction: () => unawaited(_addOrEditSchedule()),
                )
              else
                for (final spec in _schedules)
                  _buildScheduleCard(context, spec),
            ],
          ),
          // Энергопрофили.
          V2SectionCard(
            icon: Icons.tune_rounded,
            title: 'Энергопрофили',
            subtitle: 'Дом · Работа · Поездка',
            children: <Widget>[
              if (_profilesLoading && profiles == null)
                const V2LoadingState(label: 'Загрузка профилей…')
              else if (_profilesError != null && profiles == null)
                V2ErrorState(
                  message: _profilesError!,
                  onRetry: () => unawaited(_loadProfiles()),
                )
              else if (profiles != null) ...<Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    for (final profile in PowerProfile.values)
                      ChoiceChip(
                        key: Key('v2-power-profile-${profile.wireName}'),
                        avatar: Icon(_profileIcon(profile), size: 17),
                        label: Text(_profileLabel(context, profile)),
                        selected: profiles.activeProfile == profile,
                        onSelected: (_) =>
                            unawaited(_setActiveProfile(profile)),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final profile in PowerProfile.values)
                  _buildProfileCard(
                    context,
                    profile,
                    profiles.effectiveFor(profile),
                    active: profiles.activeProfile == profile,
                  ),
                if (_profilesError != null) ...<Widget>[
                  const SizedBox(height: 6),
                  V2ErrorBanner(message: _profilesError!),
                ],
              ],
            ],
          ),
          // Журнал.
          V2SectionCard(
            icon: Icons.receipt_long_outlined,
            title: 'Журнал питания',
            subtitle: 'События планировщика, настройки и применённых решений',
            trailing: IconButton(
              tooltip: context.tr('Обновить'),
              onPressed: () => setState(() {}),
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            children: <Widget>[
              if (journal.isEmpty)
                Text(
                  context.tr('Журнал пока пуст'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                for (final entry in journal.reversed.take(12))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 6,
                          runSpacing: 2,
                          children: <Widget>[
                            Text(
                              v2FormatDateTime(
                                DateTime.fromMillisecondsSinceEpoch(
                                  entry.timestampMs,
                                ),
                              ),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            V2Pill(label: entry.type),
                          ],
                        ),
                        Text(entry.message, style: theme.textTheme.bodySmall),
                      ],
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildScheduleCard(BuildContext context, PowerScheduleSpec spec) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final trigger = _scheduleTriggerText(context, spec);
    return Container(
      key: ValueKey<String>('v2-power-schedule-${spec.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.3)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      spec.name,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text(
                      trigger,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                key: Key('v2-power-schedule-switch-${spec.id}'),
                value: spec.enabled,
                onChanged: (value) => unawaited(_toggleSchedule(spec, value)),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              V2Pill(label: spec.policy.wireName, icon: Icons.policy_outlined),
              V2Pill(
                label: _targetLabel(context, spec.targetState),
                icon: Icons.power_settings_new_rounded,
              ),
              V2Pill(
                label:
                    '${context.tr('Окно')}: ${spec.activeDurationMinutes} ${context.tr('мин')}',
                icon: Icons.timer_outlined,
              ),
              if (spec.lastTriggeredAtMs != null)
                V2Pill(
                  label:
                      '${context.tr('Запуск')}: '
                      '${v2FormatDateTime(DateTime.fromMillisecondsSinceEpoch(spec.lastTriggeredAtMs!))}',
                  icon: Icons.history_rounded,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: <Widget>[
              TextButton.icon(
                key: Key('v2-power-schedule-edit-${spec.id}'),
                onPressed: () => unawaited(_addOrEditSchedule(spec)),
                icon: const Icon(Icons.edit_outlined, size: 17),
                label: const Text('Изменить'),
              ),
              TextButton.icon(
                key: Key('v2-power-schedule-delete-${spec.id}'),
                onPressed: () => unawaited(_deleteSchedule(spec)),
                icon: const Icon(Icons.delete_outline_rounded, size: 17),
                label: const Text('Удалить'),
                style: TextButton.styleFrom(foregroundColor: scheme.error),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildProfileCard(
    BuildContext context,
    PowerProfile profile,
    PowerProfileSettings settings, {
    required bool active,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: active
            ? scheme.primaryContainer.withValues(alpha: 0.35)
            : scheme.surfaceContainerHigh.withValues(alpha: 0.45),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: active
              ? scheme.primary.withValues(alpha: 0.45)
              : scheme.outlineVariant.withValues(alpha: 0.3),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(_profileIcon(profile), size: 18, color: scheme.primary),
              const SizedBox(width: 8),
              Expanded(
                child: Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      _profileLabel(context, profile),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (active)
                      V2Pill(
                        label: context.tr('Активный'),
                        icon: Icons.check_circle_outline_rounded,
                      ),
                  ],
                ),
              ),
              IconButton(
                key: Key('v2-power-profile-edit-${profile.wireName}'),
                tooltip: context.tr('Изменить профиль'),
                onPressed: () => unawaited(_editProfile(profile)),
                icon: const Icon(Icons.edit_outlined, size: 20),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              V2Pill(
                label:
                    '${context.tr('Окно до')}: ${settings.maxActiveDurationMinutes} ${context.tr('мин')}',
                icon: Icons.timer_outlined,
              ),
              V2Pill(
                label: 'BatteryGuard: < ${settings.batteryGuardPercent}%',
                icon: Icons.battery_alert_outlined,
              ),
              V2Pill(
                label: settings.defaultPolicyOverride == null
                    ? context.tr('Политика по умолчанию')
                    : settings.defaultPolicyOverride!.wireName,
                icon: Icons.policy_outlined,
              ),
              if (settings.allowRtcWake)
                V2Pill(label: 'RTC wake', icon: Icons.alarm_on_rounded),
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог расписания
// ---------------------------------------------------------------------------

class _ScheduleEditorDialog extends StatefulWidget {
  const _ScheduleEditorDialog({this.initial});

  final PowerScheduleSpec? initial;

  @override
  State<_ScheduleEditorDialog> createState() => _ScheduleEditorDialogState();
}

class _ScheduleEditorDialogState extends State<_ScheduleEditorDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _cronController;
  late final TextEditingController _intervalController;
  late final TextEditingController _durationController;
  late String _trigger;
  late PowerPolicy _policy;
  late PowerTargetState _target;
  late bool _enabled;
  DateTime? _oneTimeAt;
  String? _error;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _nameController = TextEditingController(text: initial?.name ?? '');
    _trigger = initial?.cronExpression != null
        ? 'cron'
        : (initial?.intervalMinutes != null ? 'interval' : 'oneTime');
    if (initial == null) {
      _trigger = 'cron';
    }
    _cronController = TextEditingController(
      text: initial?.cronExpression ?? '0 3 * * *',
    );
    _intervalController = TextEditingController(
      text: '${initial?.intervalMinutes ?? 60}',
    );
    _durationController = TextEditingController(
      text: '${initial?.activeDurationMinutes ?? 30}',
    );
    _policy = initial?.policy ?? PowerPolicy.smartSyncWithCap;
    _target = initial?.targetState ?? PowerTargetState.hibernate;
    _enabled = initial?.enabled ?? true;
    _oneTimeAt = initial?.oneTimeAtMs == null
        ? DateTime.now().add(const Duration(hours: 1))
        : DateTime.fromMillisecondsSinceEpoch(initial!.oneTimeAtMs!);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _cronController.dispose();
    _intervalController.dispose();
    _durationController.dispose();
    super.dispose();
  }

  Future<void> _pickOneTime() async {
    final now = DateTime.now();
    final current = _oneTimeAt ?? now.add(const Duration(hours: 1));
    final date = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(now.year - 1),
      lastDate: DateTime(now.year + 5),
    );
    if (date == null || !mounted) {
      return;
    }
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(current),
    );
    if (time == null || !mounted) {
      return;
    }
    setState(() {
      _oneTimeAt = DateTime(
        date.year,
        date.month,
        date.day,
        time.hour,
        time.minute,
      );
    });
  }

  void _submit() {
    final initial = widget.initial;
    final id = initial?.id.trim().isNotEmpty == true
        ? initial!.id
        : 'sched_${DateTime.now().microsecondsSinceEpoch}';
    final duration = int.tryParse(_durationController.text.trim()) ?? 0;
    String? cron;
    int? interval;
    int? oneTime;
    switch (_trigger) {
      case 'cron':
        cron = _cronController.text.trim();
        break;
      case 'interval':
        interval = int.tryParse(_intervalController.text.trim());
        break;
      default:
        oneTime = _oneTimeAt?.millisecondsSinceEpoch;
        break;
    }
    final spec = PowerScheduleSpec(
      id: id,
      name: _nameController.text.trim(),
      cronExpression: cron,
      intervalMinutes: interval,
      oneTimeAtMs: oneTime,
      activeDurationMinutes: duration,
      policy: _policy,
      targetState: _target,
      enabled: _enabled,
      createdAtMs: initial?.createdAtMs ?? 0,
      updatedAtMs: 0,
      lastTriggeredAtMs: initial?.lastTriggeredAtMs,
    );
    final errors = spec.validate();
    if (interval == null && _trigger == 'interval') {
      errors.add('Интервал должен быть числом');
    }
    if (errors.isNotEmpty) {
      setState(() => _error = errors.first);
      return;
    }
    Navigator.of(context).pop(spec);
  }

  @override
  Widget build(BuildContext context) {
    return V2FormDialog(
      title: widget.initial == null
          ? 'Новое расписание питания'
          : 'Изменить расписание',
      icon: Icons.schedule_rounded,
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const Key('v2-schedule-save'),
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined, size: 18),
          label: const Text('Сохранить'),
        ),
      ],
      children: <Widget>[
        if (_error != null) ...<Widget>[
          V2ErrorBanner(message: _error!),
          const SizedBox(height: 10),
        ],
        TextField(
          key: const Key('v2-schedule-name'),
          controller: _nameController,
          decoration: InputDecoration(
            labelText: context.tr('Название'),
            hintText: context.tr('Ночная синхронизация'),
            prefixIcon: const Icon(Icons.label_outline_rounded),
          ),
        ),
        const SizedBox(height: 10),
        Text(
          context.tr('Триггер'),
          style: Theme.of(context).textTheme.bodySmall
              ?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: <Widget>[
            ChoiceChip(
              key: const Key('v2-schedule-trigger-cron'),
              label: const Text('Cron'),
              selected: _trigger == 'cron',
              onSelected: (_) => setState(() => _trigger = 'cron'),
            ),
            ChoiceChip(
              key: const Key('v2-schedule-trigger-interval'),
              label: const Text('Интервал'),
              selected: _trigger == 'interval',
              onSelected: (_) => setState(() => _trigger = 'interval'),
            ),
            ChoiceChip(
              key: const Key('v2-schedule-trigger-onetime'),
              label: const Text('Разово'),
              selected: _trigger == 'oneTime',
              onSelected: (_) => setState(() => _trigger = 'oneTime'),
            ),
          ],
        ),
        const SizedBox(height: 10),
        if (_trigger == 'cron')
          TextField(
            key: const Key('v2-schedule-cron'),
            controller: _cronController,
            decoration: InputDecoration(
              labelText: context.tr('Cron-выражение'),
              hintText: '0 3 * * *',
              helperText: context.tr('Минуты часы день месяц день_недели'),
              prefixIcon: const Icon(Icons.code_rounded),
            ),
          )
        else if (_trigger == 'interval')
          TextField(
            key: const Key('v2-schedule-interval'),
            controller: _intervalController,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: context.tr('Интервал, минут (1–10080)'),
              prefixIcon: const Icon(Icons.timelapse_rounded),
            ),
          )
        else ...<Widget>[
          Wrap(
            spacing: 8,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              OutlinedButton.icon(
                key: const Key('v2-schedule-onetime-pick'),
                onPressed: () => unawaited(_pickOneTime()),
                icon: const Icon(Icons.event_rounded, size: 18),
                label: const Text('Выбрать дату и время'),
              ),
              Text(
                v2FormatDateTime(_oneTimeAt),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ],
        const SizedBox(height: 10),
        TextField(
          key: const Key('v2-schedule-duration'),
          controller: _durationController,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: context.tr('Окно активности, минут (5–960)'),
            prefixIcon: const Icon(Icons.timer_outlined),
          ),
        ),
        const SizedBox(height: 10),
        V2Dropdown<PowerPolicy>(
          key: const Key('v2-schedule-policy'),
          value: _policy,
          label: context.tr('Политика'),
          items: <(PowerPolicy, String)>[
            (
              PowerPolicy.smartSyncWithCap,
              '${PowerPolicy.smartSyncWithCap.wireName} · '
                  '${context.tr('досрочный выход при пустой очереди')}',
            ),
            (
              PowerPolicy.fixedWindow,
              '${PowerPolicy.fixedWindow.wireName} · '
                  '${context.tr('фиксированное окно')}',
            ),
            (
              PowerPolicy.stayAwake,
              '${PowerPolicy.stayAwake.wireName} · '
                  '${context.tr('не выключать')}',
            ),
          ],
          onChanged: (value) => setState(() => _policy = value),
        ),
        const SizedBox(height: 10),
        V2Dropdown<PowerTargetState>(
          key: const Key('v2-schedule-target'),
          value: _target,
          label: context.tr('Целевое состояние'),
          items: <(PowerTargetState, String)>[
            (
              PowerTargetState.hibernate,
              '${_targetLabel(context, PowerTargetState.hibernate)} (S4)',
            ),
            (
              PowerTargetState.sleep,
              '${_targetLabel(context, PowerTargetState.sleep)} (S0/S3)',
            ),
            (
              PowerTargetState.shutdown,
              '${_targetLabel(context, PowerTargetState.shutdown)} (S5)',
            ),
          ],
          onChanged: (value) => setState(() => _target = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Расписание включено'),
          value: _enabled,
          onChanged: (value) => setState(() => _enabled = value),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог профиля
// ---------------------------------------------------------------------------

class _ProfileEditResult {
  const _ProfileEditResult({
    required this.maxActiveDurationMinutes,
    required this.batteryGuardPercent,
    required this.defaultPolicyOverride,
    required this.allowRtcWake,
  });

  final int maxActiveDurationMinutes;
  final int batteryGuardPercent;
  final PowerPolicy? defaultPolicyOverride;
  final bool allowRtcWake;
}

class _ProfileEditorDialog extends StatefulWidget {
  const _ProfileEditorDialog({required this.profile, required this.initial});

  final PowerProfile profile;
  final PowerProfileSettings initial;

  @override
  State<_ProfileEditorDialog> createState() => _ProfileEditorDialogState();
}

class _ProfileEditorDialogState extends State<_ProfileEditorDialog> {
  late final TextEditingController _durationController;
  late final TextEditingController _batteryController;
  late String _policyWire;
  late bool _allowRtcWake;
  String? _error;

  @override
  void initState() {
    super.initState();
    _durationController = TextEditingController(
      text: '${widget.initial.maxActiveDurationMinutes}',
    );
    _batteryController = TextEditingController(
      text: '${widget.initial.batteryGuardPercent}',
    );
    _policyWire = widget.initial.defaultPolicyOverride?.wireName ?? '';
    _allowRtcWake = widget.initial.allowRtcWake;
  }

  @override
  void dispose() {
    _durationController.dispose();
    _batteryController.dispose();
    super.dispose();
  }

  void _submit() {
    final duration = int.tryParse(_durationController.text.trim());
    final battery = int.tryParse(_batteryController.text.trim());
    if (duration == null || duration < 5 || duration > 960) {
      setState(() => _error = 'Окно активности: число от 5 до 960 минут');
      return;
    }
    if (battery == null || battery < 5 || battery > 50) {
      setState(() => _error = 'BatteryGuard: число от 5 до 50 процентов');
      return;
    }
    PowerPolicy? policy;
    if (_policyWire.isNotEmpty) {
      try {
        policy = PowerPolicy.parse(_policyWire);
      } on FormatException {
        policy = null;
      }
    }
    Navigator.of(context).pop(
      _ProfileEditResult(
        maxActiveDurationMinutes: duration,
        batteryGuardPercent: battery,
        defaultPolicyOverride: policy,
        allowRtcWake: _allowRtcWake,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return V2FormDialog(
      title:
          '${context.tr('Профиль')}: ${_profileLabel(context, widget.profile)}',
      icon: _profileIcon(widget.profile),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const Key('v2-profile-save'),
          onPressed: _submit,
          icon: const Icon(Icons.save_outlined, size: 18),
          label: const Text('Сохранить'),
        ),
      ],
      children: <Widget>[
        if (_error != null) ...<Widget>[
          V2ErrorBanner(message: _error!),
          const SizedBox(height: 10),
        ],
        TextField(
          key: const Key('v2-profile-duration'),
          controller: _durationController,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: context.tr(
              'Максимальное окно активности, минут (5–960)',
            ),
            prefixIcon: const Icon(Icons.timer_outlined),
          ),
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('v2-profile-battery'),
          controller: _batteryController,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: context.tr('BatteryGuard, порог АКБ % (5–50)'),
            prefixIcon: const Icon(Icons.battery_alert_outlined),
          ),
        ),
        const SizedBox(height: 10),
        V2Dropdown<String>(
          key: const Key('v2-profile-policy'),
          value: _policyWire,
          label: context.tr('Политика по умолчанию'),
          items: <(String, String)>[
            ('', context.tr('Не переопределять')),
            (PowerPolicy.smartSyncWithCap.wireName, 'SMART_SYNC_WITH_CAP'),
            (PowerPolicy.fixedWindow.wireName, 'FIXED_WINDOW'),
            (PowerPolicy.stayAwake.wireName, 'STAY_AWAKE'),
          ],
          onChanged: (value) => setState(() => _policyWire = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Разрешить пробуждение по RTC'),
          value: _allowRtcWake,
          onChanged: (value) => setState(() => _allowRtcWake = value),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Локализованные подписи
// ---------------------------------------------------------------------------

String _yesNo(BuildContext context, bool value) =>
    value ? context.tr('Да') : context.tr('Нет');

String _profileLabel(BuildContext context, PowerProfile profile) {
  switch (profile) {
    case PowerProfile.home:
      return context.tr('Дом');
    case PowerProfile.work:
      return context.tr('Работа');
    case PowerProfile.trip:
      return context.tr('Поездка');
  }
}

IconData _profileIcon(PowerProfile profile) {
  switch (profile) {
    case PowerProfile.home:
      return Icons.home_outlined;
    case PowerProfile.work:
      return Icons.work_outline_rounded;
    case PowerProfile.trip:
      return Icons.luggage_outlined;
  }
}

String _targetLabel(BuildContext context, PowerTargetState state) {
  switch (state) {
    case PowerTargetState.hibernate:
      return context.tr('Гибернация');
    case PowerTargetState.sleep:
      return context.tr('Сон');
    case PowerTargetState.shutdown:
      return context.tr('Выключение');
  }
}

String _scheduleTriggerText(BuildContext context, PowerScheduleSpec spec) {
  if (spec.cronExpression != null) {
    return 'Cron: ${spec.cronExpression}';
  }
  if (spec.intervalMinutes != null) {
    return '${context.tr('Каждые')} ${spec.intervalMinutes} ${context.tr('мин')}';
  }
  final at = spec.oneTimeAtMs == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(spec.oneTimeAtMs!);
  return '${context.tr('Один раз')}: ${v2FormatDateTime(at)}';
}

IconData _stepIcon(String status) {
  switch (status) {
    case 'ok':
      return Icons.check_circle_outline_rounded;
    case 'already':
      return Icons.verified_outlined;
    case 'skipped':
      return Icons.skip_next_rounded;
    default:
      return Icons.error_outline_rounded;
  }
}

Color _stepColor(String status, ColorScheme scheme) {
  switch (status) {
    case 'ok':
    case 'already':
      return scheme.primary;
    case 'skipped':
      return scheme.onSurfaceVariant;
    default:
      return scheme.error;
  }
}

String _stepTitle(BuildContext context, PowerSetupStep step) {
  switch (step.id) {
    case 'consent':
      return context.tr('Согласие пользователя');
    case 'diagnostics':
      return context.tr('Диагностика платформы');
    case 'service':
      return context.tr('Служба питания');
    case 'hibernate':
      return context.tr('Гибернация S4');
    case 'rtc_wake':
      return 'RTCWAKE';
    case 'wake_task':
      return context.tr('Задача WakeToRun');
    default:
      return step.title;
  }
}
