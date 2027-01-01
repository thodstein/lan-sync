/// Раздел «Система» LAN Sync v2.0: динамическая иконка лаунчера Android
/// (activity-alias), OEM-фон (JobScheduler 15–1440 минут, подсказки по
/// бренду, настройки автозапуска/батареи) и статус foreground-службы звонка.
///
/// На не-Android показывается понятное состояние «Доступно на Android».
library;

import 'dart:async';

import '../../v2/platform/android_launcher_icon.dart';
import '../../v2/platform/oem_background_service.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class SystemSection extends StatefulWidget {
  const SystemSection({super.key, required this.services});

  final V2Services services;

  @override
  State<SystemSection> createState() => _SystemSectionState();
}

class _SystemSectionState extends State<SystemSection> {
  final TextEditingController _intervalController = TextEditingController(
    text: '60',
  );

  bool _loading = true;
  String? _loadError;

  LauncherIconStyle _launcherStyle = LauncherIconStyle.classic;
  bool _launcherSupported = false;
  String? _launcherPlatformError;
  bool _launcherBusy = false;
  String? _launcherError;

  OemBackgroundStatus? _oemStatus;
  OemBackgroundHints? _oemHints;
  bool _oemBusy = false;
  String? _oemError;
  bool _requireCharging = false;
  bool _requireUnmetered = false;

  bool _fgsRunning = false;
  bool _fgsBusy = false;
  String? _fgsError;

  bool get _isAndroid => widget.services.isAndroid;

  @override
  void initState() {
    super.initState();
    unawaited(_loadAll());
  }

  @override
  void dispose() {
    _intervalController.dispose();
    super.dispose();
  }

  Future<void> _loadAll() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final bridge = widget.services.platformBridge;
      final iconResult = await bridge.launcherIcon.getStyle();
      final oemStatus = await bridge.oemBackground.getStatus();
      final oemHints = await bridge.oemBackground.getHints();
      final fgsRunning = await bridge.callForegroundService.isRunning();
      if (!mounted) {
        return;
      }
      setState(() {
        _launcherStyle = iconResult.style;
        _launcherSupported = iconResult.ok;
        _launcherPlatformError = iconResult.error;
        _oemStatus = oemStatus;
        _oemHints = oemHints;
        _fgsRunning = fgsRunning;
        _loading = false;
      });
      if (oemStatus != null) {
        _intervalController.text = '${oemStatus.intervalMinutes}';
        _requireCharging = oemStatus.requireCharging;
        _requireUnmetered = oemStatus.requireUnmetered;
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _loadError = v2ErrorText(error);
      });
    }
  }

  Future<void> _applyLauncherStyle(LauncherIconStyle style) async {
    if (_launcherBusy || style == _launcherStyle) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Сменить иконку лаунчера?',
      message:
          'Лаунчер может перезапуститься, а ярлык LAN Sync на рабочем столе — '
          'обновиться. Продолжить?',
      confirmLabel: 'Сменить',
      icon: Icons.apps_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _launcherBusy = true;
      _launcherError = null;
    });
    try {
      final result = await widget.services.platformBridge.launcherIcon.setStyle(
        style,
      );
      if (!mounted) {
        return;
      }
      if (result.ok) {
        setState(() {
          _launcherStyle = result.style;
          _launcherSupported = true;
          _launcherPlatformError = null;
          _launcherBusy = false;
        });
        v2Snack(context, 'Иконка лаунчера обновлена');
      } else {
        setState(() {
          _launcherBusy = false;
          _launcherError = _launcherErrorText(context, result.error);
        });
        v2Snack(context, _launcherError!);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _launcherBusy = false;
        _launcherError = v2ErrorText(error);
      });
    }
  }

  Future<void> _scheduleOem() async {
    if (_oemBusy) {
      return;
    }
    final interval = int.tryParse(_intervalController.text.trim());
    if (interval == null ||
        interval < oemBackgroundMinIntervalMinutes ||
        interval > oemBackgroundMaxIntervalMinutes) {
      setState(() {
        _oemError = context.tr('Интервал: целое число от 15 до 1440 минут');
      });
      return;
    }
    setState(() {
      _oemBusy = true;
      _oemError = null;
    });
    try {
      final result = await widget.services.platformBridge.oemBackground
          .schedule(
            intervalMinutes: interval,
            requireCharging: _requireCharging,
            requireUnmetered: _requireUnmetered,
          );
      if (!mounted) {
        return;
      }
      if (result.ok) {
        final status = await widget.services.platformBridge.oemBackground
            .getStatus();
        if (!mounted) {
          return;
        }
        setState(() {
          _oemStatus =
              status ??
              OemBackgroundStatus(
                scheduled: true,
                intervalMinutes: interval,
                requireCharging: _requireCharging,
                requireUnmetered: _requireUnmetered,
                requireNetwork: false,
                lastRunMs: 0,
                lastScheduleMs: DateTime.now().millisecondsSinceEpoch,
                jobId: 0,
              );
          _oemBusy = false;
          _oemError = null;
        });
        v2Snack(context, 'OEM-фон запланирован');
      } else {
        final message = _oemReasonText(context, result.reason);
        setState(() {
          _oemBusy = false;
          _oemError = message;
        });
        v2Snack(context, message);
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _oemBusy = false;
        _oemError = v2ErrorText(error);
      });
    }
  }

  Future<void> _cancelOem() async {
    if (_oemBusy) {
      return;
    }
    setState(() {
      _oemBusy = true;
      _oemError = null;
    });
    try {
      final ok = await widget.services.platformBridge.oemBackground.cancel();
      final status = await widget.services.platformBridge.oemBackground
          .getStatus();
      if (!mounted) {
        return;
      }
      setState(() {
        final previous = _oemStatus;
        if (status != null) {
          _oemStatus = status;
        } else if (ok && previous != null) {
          _oemStatus = OemBackgroundStatus(
            scheduled: false,
            intervalMinutes: previous.intervalMinutes,
            requireCharging: previous.requireCharging,
            requireUnmetered: previous.requireUnmetered,
            requireNetwork: previous.requireNetwork,
            lastRunMs: previous.lastRunMs,
            lastScheduleMs: previous.lastScheduleMs,
            jobId: previous.jobId,
          );
        }
        _oemBusy = false;
        if (!ok) {
          _oemError = context.tr('Не удалось отменить OEM-фон');
        }
      });
      v2Snack(
        context,
        ok ? 'OEM-фон отменён' : context.tr('Не удалось отменить OEM-фон'),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _oemBusy = false;
        _oemError = v2ErrorText(error);
      });
    }
  }

  Future<void> _openOemSettings(
    Future<bool> Function() action, {
    required String okMessage,
    required String failMessage,
  }) async {
    if (_oemBusy) {
      return;
    }
    setState(() {
      _oemBusy = true;
      _oemError = null;
    });
    try {
      final ok = await action();
      if (!mounted) {
        return;
      }
      setState(() {
        _oemBusy = false;
        if (!ok) {
          _oemError = context.tr(failMessage);
        }
      });
      v2Snack(context, ok ? okMessage : context.tr(failMessage));
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _oemBusy = false;
        _oemError = v2ErrorText(error);
      });
    }
  }

  Future<void> _refreshFgs() async {
    if (_fgsBusy) {
      return;
    }
    setState(() {
      _fgsBusy = true;
      _fgsError = null;
    });
    try {
      final running = await widget.services.platformBridge.callForegroundService
          .isRunning();
      if (!mounted) {
        return;
      }
      setState(() {
        _fgsRunning = running;
        _fgsBusy = false;
      });
      v2Snack(
        context,
        running
            ? context.tr('FGS звонка запущена')
            : context.tr('FGS звонка не запущена'),
      );
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _fgsBusy = false;
        _fgsError = v2ErrorText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final platformLabel = widget.services.isAndroid
        ? 'Android'
        : (widget.services.isWindows ? 'Windows' : 'Desktop');
    return SingleChildScrollView(
      key: const Key('v2-system-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          V2HeroCard(
            icon: Icons.settings_suggest_outlined,
            title: 'Система и платформа',
            subtitle:
                'Launcher-иконка, OEM-фон, батарея и foreground-служба звонка '
                'на Android. Управление только реальными платформенными '
                'вызовами.',
            pills: <Widget>[
              V2Pill(
                label: platformLabel,
                icon: widget.services.isAndroid
                    ? Icons.android_rounded
                    : Icons.computer_rounded,
              ),
              if (!_loading)
                V2Pill(
                  label: _isAndroid
                      ? context.tr('Android-функции доступны')
                      : context.tr('Доступно на Android'),
                  icon: _isAndroid
                      ? Icons.check_circle_outline_rounded
                      : Icons.android_rounded,
                  color: _isAndroid ? scheme.primary : scheme.onSurfaceVariant,
                ),
            ],
            trailing: IconButton(
              key: const Key('v2-system-refresh'),
              tooltip: context.tr('Обновить'),
              onPressed: _loading ? null : () => unawaited(_loadAll()),
              icon: _loading
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh_rounded),
            ),
          ),
          const SizedBox(height: 12),
          if (_loadError != null) ...<Widget>[
            V2ErrorBanner(
              message: _loadError!,
              onRetry: () => unawaited(_loadAll()),
            ),
            const SizedBox(height: 10),
          ],
          if (_loading)
            const V2LoadingState(label: 'Проверка платформенных сервисов…')
          else if (!_isAndroid)
            _buildAndroidOnly(context)
          else ...<Widget>[
            _buildLauncherCard(context),
            _buildOemCard(context),
            _buildFgsCard(context),
          ],
          _buildOmniCoreCard(context),
        ],
      ),
    );
  }

  Widget _buildOmniCoreCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final availability = widget.services.omnicoreAvailability;
    final support = availability.hostSupport;
    final supportedCount = availability.supportedHostCount;
    final hostWord = context.tr('Хост');
    final modeLabel = availability.isHostMode
        ? context.tr('Модуль OmniCore')
        : context.tr('Автономный режим (Standalone)');
    return V2SectionCard(
      key: const Key('v2-system-omnicore'),
      icon: Icons.hub_outlined,
      title: 'Интеграция с OmniCore',
      subtitle: 'Необязательный режим модуля: LAN Sync полностью работает без OmniCore (Standalone).',
      children: <Widget>[
        Align(
          alignment: Alignment.centerLeft,
          child: V2Pill(
            label: modeLabel,
            icon: availability.isHostMode
                ? Icons.hub_rounded
                : Icons.public_off_rounded,
            color: availability.isHostMode
                ? scheme.primary
                : scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),
        V2InfoBanner(
          message: availability.summary,
          icon: Icons.info_outline_rounded,
        ),
        const SizedBox(height: 8),
        V2MetaRow(label: context.tr('Режим OmniCore'), value: modeLabel),
        V2MetaRow(
          label: context.tr('Named pipe'),
          value: availability.pipeName,
        ),
        V2MetaRow(
          label: context.tr('Хост доступен'),
          value: availability.reachable ? context.tr('Да') : context.tr('Нет'),
        ),
        V2MetaRow(
          label: context.tr('Хосты OmniCore'),
          value: '$supportedCount / ${support.length}',
        ),
        if (availability.unlocked != null)
          V2MetaRow(
            label: context.tr('Ключ хоста разблокирован'),
            value: availability.unlocked!
                ? context.tr('Да')
                : context.tr('Нет'),
          ),
        if (availability.probeDurationMs != null)
          V2MetaRow(
            label: context.tr('Проверка'),
            value: '${availability.probeDurationMs} ${context.tr('мс')}',
          ),
        for (final entry in support.entries)
          V2MetaRow(
            label: '$hostWord: ${entry.key}',
            value: entry.value
                ? context.tr('Доступен')
                : context.tr('Нет в IPC v1.0'),
          ),
        if (availability.reasons.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            context.tr('Почему не выбран режим OmniCore:'),
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 4),
          for (final reason in availability.reasons)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Text(
                reason,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildAndroidOnly(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return V2SectionCard(
      key: const Key('v2-system-android-only'),
      icon: Icons.android_rounded,
      title: 'Доступно на Android',
      subtitle:
          'Динамическая иконка лаунчера, OEM-фон и foreground-служба звонка '
          'работают на Android 10–15.',
      children: <Widget>[
        const V2InfoBanner(
          message:
              'На этой платформе Android-настройки не применяются. '
              'Питание ПК доступно в разделе «Питание ПК», AI и медиатека '
              'работают на всех платформах.',
          icon: Icons.info_outline_rounded,
        ),
        const SizedBox(height: 8),
        V2MetaRow(
          label: context.tr('Иконка лаунчера'),
          value: context.tr('Доступно на Android'),
        ),
        V2MetaRow(
          label: context.tr('OEM-фон и батарея'),
          value: context.tr('Доступно на Android'),
        ),
        V2MetaRow(
          label: context.tr('Foreground-служба звонка'),
          value: context.tr('Доступно на Android'),
        ),
        const SizedBox(height: 8),
        Text(
          _launcherPlatformError == 'unsupported_platform'
              ? context.tr(
                  'Платформенный мост подтвердил: Android не обнаружен.',
                )
              : context.tr(
                  'Состояние платформы проверено без обращения к Android-каналу.',
                ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildLauncherCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final supported = _launcherSupported;
    return V2SectionCard(
      key: const Key('v2-system-launcher'),
      icon: Icons.apps_rounded,
      title: 'Иконка лаунчера',
      subtitle: 'Динамическая смена через activity-alias (classic/teal/dark)',
      trailing: _launcherBusy
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label:
                  '${context.tr('Текущая')}: ${_launcherStyleLabel(context, _launcherStyle)}',
              icon: Icons.check_circle_outline_rounded,
            ),
            V2Pill(
              label: supported
                  ? context.tr('Поддерживается')
                  : context.tr('Недоступно'),
              icon: supported ? Icons.verified_outlined : Icons.block_rounded,
              color: supported ? scheme.primary : scheme.error,
            ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: <Widget>[
            for (final style in LauncherIconStyle.values)
              ChoiceChip(
                key: Key('v2-system-icon-${style.wireName}'),
                label: Text(_launcherStyleLabel(context, style)),
                selected: _launcherStyle == style,
                onSelected: (!supported || _launcherBusy)
                    ? null
                    : (_) => unawaited(_applyLauncherStyle(style)),
              ),
          ],
        ),
        const SizedBox(height: 8),
        const V2InfoBanner(
          message:
              'При смене иконки лаунчер может перезапуститься, а ярлык на '
              'рабочем столе — обновиться. Это нормальное поведение Android.',
          icon: Icons.restart_alt_rounded,
        ),
        if (_launcherError != null) ...<Widget>[
          const SizedBox(height: 8),
          V2ErrorBanner(message: _launcherError!),
        ] else if (!supported && _launcherPlatformError != null) ...<Widget>[
          const SizedBox(height: 8),
          V2ErrorBanner(
            message: _launcherErrorText(context, _launcherPlatformError),
          ),
        ],
        const SizedBox(height: 6),
        Text(
          context.tr(
            'Поддерживаемые стили: классическая, Teal и тёмная. Смена не '
            'затрагивает данные приложения.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildOemCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = _oemStatus;
    final hints = _oemHints;
    return V2SectionCard(
      key: const Key('v2-system-oem'),
      icon: Icons.battery_charging_full_rounded,
      title: 'OEM-фон и батарея',
      subtitle:
          'JobScheduler каждые 15–1440 минут, подсказки по бренду и '
          'исключения из оптимизации батареи',
      trailing: IconButton(
        key: const Key('v2-system-oem-refresh'),
        tooltip: context.tr('Обновить статус'),
        onPressed: _oemBusy
            ? null
            : () async {
                final next = await widget.services.platformBridge.oemBackground
                    .getStatus();
                if (!mounted) {
                  return;
                }
                setState(() => _oemStatus = next);
              },
        icon: const Icon(Icons.refresh_rounded, size: 20),
      ),
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: (status?.scheduled ?? false)
                  ? context.tr('Запланирован')
                  : context.tr('Не запланирован'),
              icon: (status?.scheduled ?? false)
                  ? Icons.event_available_rounded
                  : Icons.event_busy_rounded,
              color: (status?.scheduled ?? false)
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
            if (status != null) ...<Widget>[
              V2Pill(
                label:
                    '${context.tr('Интервал')}: ${status.intervalMinutes} ${context.tr('мин')}',
                icon: Icons.timer_outlined,
              ),
              if (status.requireCharging)
                V2Pill(
                  label: context.tr('Только при зарядке'),
                  icon: Icons.battery_charging_full_rounded,
                ),
              if (status.requireUnmetered)
                V2Pill(
                  label: context.tr('Только безлимитная сеть'),
                  icon: Icons.wifi_rounded,
                ),
              V2Pill(
                label:
                    '${context.tr('Последний запуск')}: ${v2FormatDateTime(status.lastRun)}',
                icon: Icons.history_rounded,
              ),
            ],
          ],
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('v2-system-oem-interval'),
          controller: _intervalController,
          enabled: !_oemBusy,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: context.tr('Интервал, минут (15–1440)'),
            prefixIcon: const Icon(Icons.timer_outlined),
            helperText: context.tr('Минимум 15 минут, максимум 1440 минут'),
          ),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final preset in const <int>[15, 60, 240, 720])
              ActionChip(
                key: Key('v2-system-oem-preset-$preset'),
                label: Text('$preset ${context.tr('мин')}'),
                onPressed: _oemBusy
                    ? null
                    : () =>
                          setState(() => _intervalController.text = '$preset'),
              ),
          ],
        ),
        SwitchListTile(
          key: const Key('v2-system-oem-charging'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Только при зарядке'),
          value: _requireCharging,
          onChanged: _oemBusy
              ? null
              : (value) => setState(() => _requireCharging = value),
        ),
        SwitchListTile(
          key: const Key('v2-system-oem-unmetered'),
          contentPadding: EdgeInsets.zero,
          title: const Text('Только безлимитная сеть'),
          value: _requireUnmetered,
          onChanged: _oemBusy
              ? null
              : (value) => setState(() => _requireUnmetered = value),
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            FilledButton.icon(
              key: const Key('v2-system-oem-schedule'),
              onPressed: _oemBusy ? null : () => unawaited(_scheduleOem()),
              icon: _oemBusy
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.schedule_rounded, size: 18),
              label: const Text('Запланировать'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-system-oem-cancel'),
              onPressed: _oemBusy || !(status?.scheduled ?? false)
                  ? null
                  : () => unawaited(_cancelOem()),
              icon: const Icon(Icons.cancel_outlined, size: 18),
              label: const Text('Отменить'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-system-oem-autostart'),
              onPressed: _oemBusy
                  ? null
                  : () => unawaited(
                      _openOemSettings(
                        widget
                            .services
                            .platformBridge
                            .oemBackground
                            .openOemAutostartSettings,
                        okMessage: 'Открыты настройки автозапуска',
                        failMessage: 'Не удалось открыть настройки автозапуска',
                      ),
                    ),
              icon: const Icon(Icons.rocket_launch_outlined, size: 18),
              label: const Text('Автозапуск'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-system-oem-battery-settings'),
              onPressed: _oemBusy
                  ? null
                  : () => unawaited(
                      _openOemSettings(
                        widget
                            .services
                            .platformBridge
                            .oemBackground
                            .openBatteryOptimizationSettings,
                        okMessage: 'Открыты настройки батареи',
                        failMessage: 'Не удалось открыть настройки батареи',
                      ),
                    ),
              icon: const Icon(Icons.battery_alert_outlined, size: 18),
              label: const Text('Настройки батареи'),
            ),
            OutlinedButton.icon(
              key: const Key('v2-system-oem-battery-exempt'),
              onPressed: _oemBusy
                  ? null
                  : () => unawaited(
                      _openOemSettings(
                        widget
                            .services
                            .platformBridge
                            .oemBackground
                            .requestIgnoreBatteryOptimization,
                        okMessage: 'Запрос исключения из оптимизации отправлен',
                        failMessage:
                            'Не удалось запросить исключение из оптимизации',
                      ),
                    ),
              icon: const Icon(Icons.battery_saver_outlined, size: 18),
              label: const Text('Исключение из оптимизации'),
            ),
          ],
        ),
        if (_oemError != null) ...<Widget>[
          const SizedBox(height: 8),
          V2ErrorBanner(message: _oemError!),
        ],
        if (hints != null) ...<Widget>[
          const SizedBox(height: 12),
          V2SubHeader(
            title: 'Подсказки по бренду',
            icon: Icons.lightbulb_outline_rounded,
            trailing: V2Pill(
              label: _brandLabel(context, hints.brand),
              icon: Icons.phone_android_rounded,
            ),
          ),
          if (hints.model.trim().isNotEmpty ||
              hints.manufacturer.trim().isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                '${hints.manufacturer} ${hints.model}'.trim(),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ),
          for (final step in hints.steps)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.check_circle_outline_rounded,
                    size: 17,
                    color: scheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          step.title,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          step.description,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            height: 1.35,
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
    );
  }

  Widget _buildFgsCard(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return V2SectionCard(
      key: const Key('v2-system-fgs'),
      icon: Icons.call_rounded,
      title: 'Foreground-служба звонка',
      subtitle: 'FGS типов camera|microphone — только во время видеозвонка',
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: _fgsRunning
                  ? context.tr('Запущена')
                  : context.tr('Не запущена'),
              icon: _fgsRunning
                  ? Icons.fiber_manual_record_rounded
                  : Icons.stop_circle_outlined,
              color: _fgsRunning ? scheme.primary : scheme.onSurfaceVariant,
            ),
            V2Pill(label: 'camera|microphone', icon: Icons.videocam_outlined),
          ],
        ),
        const SizedBox(height: 8),
        const V2InfoBanner(
          message:
              'Служба запускается только при активном видеозвонке. Ручной '
              'запуск без звонка не выполняется — здесь доступен только '
              'просмотр статуса.',
          icon: Icons.info_outline_rounded,
        ),
        if (_fgsError != null) ...<Widget>[
          const SizedBox(height: 8),
          V2ErrorBanner(message: _fgsError!),
        ],
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const Key('v2-system-fgs-refresh'),
            onPressed: _fgsBusy ? null : () => unawaited(_refreshFgs()),
            icon: _fgsBusy
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Обновить статус'),
          ),
        ),
        const SizedBox(height: 6),
        Text(
          context.tr(
            'Статус читается из нативного канала lan_sync/native без запуска '
            'новой службы.',
          ),
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  String _launcherStyleLabel(BuildContext context, LauncherIconStyle style) {
    switch (style) {
      case LauncherIconStyle.classic:
        return context.tr('Классическая');
      case LauncherIconStyle.teal:
        return 'Teal';
      case LauncherIconStyle.dark:
        return context.tr('Тёмная');
    }
  }

  String _launcherErrorText(BuildContext context, String? code) {
    if (code == null || code.isEmpty) {
      return '';
    }
    if (code.startsWith('platform_error:')) {
      final suffix = code.substring('platform_error:'.length);
      return '${context.tr('Ошибка платформы')}: $suffix';
    }
    switch (code) {
      case 'unsupported_platform':
        return context.tr('Доступно только на Android');
      case 'unsupported':
        return context.tr('Смена иконки не поддерживается этой сборкой');
      case 'missing_plugin':
        return context.tr('Нативный плагин недоступен');
      case 'invalid_response':
        return context.tr('Некорректный ответ платформы');
      case 'unavailable':
        return context.tr('Сервис недоступен');
      default:
        return code;
    }
  }

  String _oemReasonText(BuildContext context, String? reason) {
    if (reason == null || reason.isEmpty) {
      return context.tr('Не удалось запланировать OEM-фон');
    }
    if (reason.startsWith('platform_error:')) {
      final suffix = reason.substring('platform_error:'.length);
      return '${context.tr('Ошибка платформы')}: $suffix';
    }
    switch (reason) {
      case 'invalid_interval':
        return context.tr('Интервал: целое число от 15 до 1440 минут');
      case 'unsupported_platform':
        return context.tr('Доступно только на Android');
      case 'rejected':
        return context.tr('Система отклонила планирование');
      case 'missing_plugin':
        return context.tr('Нативный плагин недоступен');
      case 'unavailable':
        return context.tr('Сервис недоступен');
      default:
        return context.tr('Не удалось запланировать OEM-фон');
    }
  }

  String _brandLabel(BuildContext context, String brand) {
    switch (brand) {
      case 'xiaomi':
        return 'Xiaomi / Redmi / POCO';
      case 'huawei':
        return 'Huawei / Honor';
      case 'samsung':
        return 'Samsung';
      case 'oneplus':
        return 'OnePlus';
      case 'oppo':
        return 'OPPO / Realme';
      case 'vivo':
        return 'vivo / iQOO';
      default:
        return context.tr('Другие устройства');
    }
  }
}
