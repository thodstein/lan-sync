/// Раздел «Голосовой помощник» LAN Sync v2.0: Push-to-Talk, состояние
/// контура, история команд, Kill-Switch, отчёты и Privacy Gate экрана.
library;

import 'dart:async';

import '../../v2/agent/kill_switch.dart' show KillSwitchReason;
import '../../v2/agent/screen_privacy.dart';
import '../../v2/agent/voice_models.dart';
import '../../v2/agent/voice_screen_agent.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class VoiceAgentSection extends StatefulWidget {
  const VoiceAgentSection({super.key, required this.services});

  final V2Services services;

  @override
  State<VoiceAgentSection> createState() => _VoiceAgentSectionState();
}

class _VoiceAgentSectionState extends State<VoiceAgentSection> {
  VoiceAgentState _state = VoiceAgentState.idle;
  PttOrigin _origin = PttOrigin.desktopHotkey;
  bool _pttBusy = false;
  bool _cancelBusy = false;
  String? _errorMessage;
  final List<AgentReport> _recentReports = <AgentReport>[];
  StreamSubscription<VoiceAgentState>? _stateSubscription;
  StreamSubscription<AgentReport>? _reportSubscription;

  V2Services get _services => widget.services;
  VoiceScreenAgent get _agent => _services.voiceAgent;

  @override
  void initState() {
    super.initState();
    _state = _agent.state;
    _stateSubscription = _agent.stateStream.listen((state) {
      if (!mounted) {
        return;
      }
      setState(() => _state = state);
    });
    _reportSubscription = _agent.reportStream.listen((report) {
      if (!mounted) {
        return;
      }
      setState(() {
        if (_recentReports.every(
          (item) => item.commandId != report.commandId,
        )) {
          _recentReports.add(report);
          if (_recentReports.length > 5) {
            _recentReports.removeAt(0);
          }
        }
        if (!report.success &&
            report.error != null &&
            report.error!.trim().isNotEmpty) {
          _errorMessage = report.error;
        }
      });
    });
  }

  @override
  void dispose() {
    _stateSubscription?.cancel();
    _reportSubscription?.cancel();
    super.dispose();
  }

  Future<void> _startPtt() async {
    if (_pttBusy || _agent.isPushToTalkActive || _agent.isCommandRunning) {
      return;
    }
    setState(() {
      _pttBusy = true;
      _errorMessage = null;
    });
    try {
      final started = await _agent.startPushToTalk(origin: _origin);
      if (!mounted) {
        return;
      }
      setState(() {
        _pttBusy = false;
        if (!started) {
          _errorMessage =
              'Не удалось начать запись: проверьте микрофон/разрешение или '
              'дождитесь завершения текущей команды.';
        }
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _pttBusy = false;
        _errorMessage = v2ErrorText(error);
      });
    }
  }

  Future<void> _stopPtt() async {
    if (_pttBusy || !_agent.isPushToTalkActive) {
      return;
    }
    setState(() => _pttBusy = true);
    try {
      final report = await _agent.stopPushToTalk();
      if (!mounted) {
        return;
      }
      setState(() {
        _pttBusy = false;
        if (report != null) {
          if (!_recentReports.any(
            (item) => item.commandId == report.commandId,
          )) {
            _recentReports.add(report);
            if (_recentReports.length > 5) {
              _recentReports.removeAt(0);
            }
          }
          if (report.success) {
            _errorMessage = null;
          } else {
            _errorMessage = report.error ?? report.message;
          }
        }
      });
      if (report != null) {
        v2Snack(
          context,
          report.success
              ? '${context.tr('Готово')}: ${report.message}'
              : '${context.tr('Ошибка')}: ${report.error ?? report.message}',
        );
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _pttBusy = false;
        _errorMessage = v2ErrorText(error);
      });
    }
  }

  Future<void> _triggerKillSwitch() async {
    if (_cancelBusy) {
      return;
    }
    setState(() {
      _cancelBusy = true;
      _errorMessage = null;
    });
    try {
      _agent.killSwitch.trigger(KillSwitchReason.manual, detail: 'Кнопка UI');
      await _agent.cancel();
      if (!mounted) {
        return;
      }
      setState(() => _cancelBusy = false);
      v2Snack(context, 'Kill-Switch сработал: выполнение остановлено');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _cancelBusy = false;
        _errorMessage = v2ErrorText(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = _state;
    final listening =
        state == VoiceAgentState.listening || _agent.isPushToTalkActive;
    final stateColor = switch (state) {
      VoiceAgentState.idle => scheme.onSurfaceVariant,
      VoiceAgentState.listening => scheme.primary,
      VoiceAgentState.recognizing ||
      VoiceAgentState.thinking ||
      VoiceAgentState.speaking => scheme.tertiary,
      VoiceAgentState.error => scheme.error,
    };
    final history = _agent.history;
    final privacyGate = _agent.privacyGate;
    final remoteControl = _agent.remoteControl;
    return SingleChildScrollView(
      key: const Key('v2-voice-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_errorMessage != null) ...<Widget>[
            V2ErrorBanner(message: _errorMessage!),
            const SizedBox(height: 10),
          ],
          V2SectionCard(
            icon: Icons.mic_none_rounded,
            title: 'Push-to-Talk',
            subtitle: 'Удерживайте кнопку для записи команды (Alt+Space на ПК)',
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  Text(
                    context.tr('Источник команды'),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  ChoiceChip(
                    key: const Key('v2-voice-origin-pc'),
                    avatar: const Icon(Icons.computer_rounded, size: 17),
                    label: const Text('ПК'),
                    selected: _origin == PttOrigin.desktopHotkey,
                    onSelected: _pttBusy
                        ? null
                        : (_) =>
                              setState(() => _origin = PttOrigin.desktopHotkey),
                  ),
                  ChoiceChip(
                    key: const Key('v2-voice-origin-android'),
                    avatar: const Icon(Icons.smartphone_rounded, size: 17),
                    label: const Text('Android'),
                    selected: _origin == PttOrigin.androidButton,
                    onSelected: _pttBusy
                        ? null
                        : (_) =>
                              setState(() => _origin = PttOrigin.androidButton),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Semantics(
                button: true,
                label: context.tr('Удерживайте для голосовой команды'),
                child: Listener(
                  key: const Key('v2-voice-ptt'),
                  behavior: HitTestBehavior.opaque,
                  onPointerDown: (_) => unawaited(_startPtt()),
                  onPointerUp: (_) => unawaited(_stopPtt()),
                  onPointerCancel: (_) => unawaited(_stopPtt()),
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 150),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 18,
                    ),
                    decoration: BoxDecoration(
                      color: listening
                          ? scheme.primaryContainer
                          : scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: listening
                            ? scheme.primary
                            : scheme.outlineVariant,
                        width: listening ? 1.5 : 1,
                      ),
                    ),
                    child: Column(
                      children: <Widget>[
                        Icon(
                          listening
                              ? Icons.mic_rounded
                              : Icons.mic_none_rounded,
                          size: 30,
                          color: listening
                              ? scheme.primary
                              : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 6),
                        Text(
                          listening
                              ? context.tr(
                                  'Идёт запись — отпустите для отправки',
                                )
                              : context.tr('Удерживайте для голосовой команды'),
                          textAlign: TextAlign.center,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  V2Pill(
                    label: _stateLabel(context, state),
                    icon: _stateIcon(state),
                    color: stateColor,
                  ),
                  if (_agent.isCommandRunning)
                    V2Pill(
                      label: context.tr('Команда выполняется'),
                      icon: Icons.hourglass_top_rounded,
                    ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('v2-voice-kill-switch'),
                    onPressed: _cancelBusy
                        ? null
                        : () => unawaited(_triggerKillSwitch()),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: scheme.error,
                      side: BorderSide(
                        color: scheme.error.withValues(alpha: 0.5),
                      ),
                    ),
                    icon: _cancelBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.stop_circle_outlined, size: 18),
                    label: const Text('Kill-Switch / Стоп'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const V2InfoBanner(
                message:
                    'Kill-Switch также срабатывает по Esc×3, Ctrl+Shift+Esc или '
                    'резкому движению мыши и мгновенно прерывает сценарий.',
                icon: Icons.emergency_outlined,
              ),
            ],
          ),
          // Последние отчёты.
          V2SectionCard(
            icon: Icons.assignment_turned_in_outlined,
            title: 'Последние отчёты',
            subtitle: 'Результаты выполнения голосовых команд',
            children: <Widget>[
              if (_recentReports.isEmpty)
                Text(
                  context.tr('Отчётов пока нет'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                for (final report in _recentReports.reversed)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            V2Pill(
                              label: report.success
                                  ? context.tr('Успешно')
                                  : context.tr('Ошибка'),
                              icon: report.success
                                  ? Icons.check_circle_outline_rounded
                                  : Icons.error_outline_rounded,
                              color: report.success
                                  ? scheme.primary
                                  : scheme.error,
                            ),
                            Text(
                              v2FormatTime(report.startedAt),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            V2Pill(
                              label: '${report.durationMs} ${context.tr('мс')}',
                            ),
                            if (report.actions.isNotEmpty)
                              V2Pill(
                                label:
                                    '${context.tr('действий')}: ${report.actions.length}',
                                icon: Icons.touch_app_outlined,
                              ),
                            if (report.killSwitchTriggered)
                              V2Pill(
                                label: 'Kill-Switch',
                                icon: Icons.emergency_outlined,
                                color: scheme.error,
                              ),
                            if (report.confirmationDenied)
                              V2Pill(
                                label: context.tr('Подтверждение отклонено'),
                                icon: Icons.block_rounded,
                                color: scheme.tertiary,
                              ),
                            if (report.usedLocalVlm)
                              V2Pill(
                                label: 'Локальный VLM',
                                icon: Icons.computer_rounded,
                              ),
                          ],
                        ),
                        if (report.command.trim().isNotEmpty)
                          Text(
                            '${context.tr('Команда')}: ${report.command}',
                            style: theme.textTheme.bodySmall,
                          ),
                        Text(
                          report.error == null || report.error!.trim().isEmpty
                              ? report.message
                              : '${report.message} · ${report.error}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: report.success
                                ? scheme.onSurfaceVariant
                                : scheme.error,
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
          // История команд.
          V2SectionCard(
            icon: Icons.history_rounded,
            title: 'История команд',
            subtitle: 'Без секретов: текст редактируется перед записью',
            children: <Widget>[
              if (history.isEmpty)
                Text(
                  context.tr('Команд пока нет'),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                for (final record in history.reversed.take(12))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          record.success
                              ? Icons.check_circle_outline_rounded
                              : Icons.error_outline_rounded,
                          size: 16,
                          color: record.success ? scheme.primary : scheme.error,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                record.redactedText,
                                style: theme.textTheme.bodySmall,
                              ),
                              Wrap(
                                spacing: 6,
                                runSpacing: 2,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: <Widget>[
                                  Text(
                                    v2FormatDateTime(record.at),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  Text(
                                    _originLabel(context, record.origin),
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  if (record.dangerous)
                                    V2Pill(
                                      label: context.tr('Опасная команда'),
                                      color: scheme.tertiary,
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
          // Удалённое управление.
          V2SectionCard(
            icon: Icons.settings_remote_outlined,
            title: 'Удалённое управление',
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  V2Pill(
                    label: remoteControl == null
                        ? context.tr('Не подключено')
                        : context.tr('Подключено'),
                    icon: remoteControl == null
                        ? Icons.link_off_rounded
                        : Icons.link_rounded,
                    color: remoteControl == null
                        ? scheme.onSurfaceVariant
                        : scheme.primary,
                  ),
                  V2Pill(
                    label:
                        '${context.tr('Записей аудита')}: '
                        '${remoteControl?.audit.length ?? 0}',
                    icon: Icons.receipt_long_outlined,
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                remoteControl == null
                    ? context.tr(
                        'Удалённое управление с Android не подключено: '
                        'требуется привязка подписанных конвертов через '
                        'iroh/#control.',
                      )
                    : context.tr(
                        'Принимаются только подписанные Ed25519-конверты '
                        'с authorized-устройств; повторы отклоняются.',
                      ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (remoteControl != null &&
                  remoteControl.audit.isNotEmpty) ...<Widget>[
                const SizedBox(height: 6),
                for (final entry in remoteControl.audit.reversed.take(5))
                  Text(
                    '${v2FormatTime(entry.at)} · ${entry.deviceId} · '
                    '${entry.status}',
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ],
          ),
          // Privacy Gate экрана.
          V2SectionCard(
            icon: Icons.privacy_tip_outlined,
            title: 'Privacy Gate экрана',
            subtitle: 'Окна с паролями и банками маскируются, облако для них запрещено',
            trailing: IconButton(
              tooltip: context.tr('Очистить журнал'),
              onPressed: () {
                privacyGate.clearAudit();
                setState(() {});
              },
              icon: const Icon(Icons.delete_sweep_outlined, size: 20),
            ),
            children: <Widget>[
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  V2Pill(
                    label:
                        '${context.tr('Запрещённые процессы')}: '
                        '${ScreenPrivacyGate.defaultBlacklistedProcesses.length}',
                    icon: Icons.block_rounded,
                  ),
                  V2Pill(
                    label:
                        '${context.tr('Ключевые слова окон')}: '
                        '${ScreenPrivacyGate.defaultBlacklistedTitleKeywords.length}',
                    icon: Icons.title_rounded,
                  ),
                  V2Pill(
                    label:
                        '${context.tr('Записей аудита')}: '
                        '${privacyGate.auditLog.length}',
                    icon: Icons.receipt_long_outlined,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '${context.tr('Чёрный список процессов')}: '
                '${ScreenPrivacyGate.defaultBlacklistedProcesses.join(', ')}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${context.tr('Чёрный список окон')}: '
                '${ScreenPrivacyGate.defaultBlacklistedTitleKeywords.join(', ')}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '${context.tr('Только локальный VLM')}: '
                '${ScreenPrivacyGate.defaultStrictLocalTitleKeywords.join(', ')}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (privacyGate.auditLog.isNotEmpty) ...<Widget>[
                const Divider(height: 20),
                for (final entry in privacyGate.auditLog.take(5))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Text(
                      '${v2FormatTime(entry.at)} · ${entry.processName} · '
                      '${entry.action} · ${entry.matchedRule}',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
              ],
            ],
          ),
          // Настройки и ограничения.
          V2SectionCard(
            icon: Icons.tune_rounded,
            title: 'Параметры и требования',
            children: <Widget>[
              V2MetaRow(
                label: context.tr('Максимум записи PTT'),
                value:
                    '${_agent.config.pttMaxDuration.inSeconds} ${context.tr('с')}',
              ),
              V2MetaRow(
                label: context.tr('Минимум записи PTT'),
                value:
                    '${_agent.config.minPttDuration.inMilliseconds} ${context.tr('мс')}',
              ),
              V2MetaRow(
                label: context.tr('Тайм-аут STT'),
                value:
                    '${_agent.config.sttTimeout.inSeconds} ${context.tr('с')}',
              ),
              V2MetaRow(
                label: context.tr('Тайм-аут TTS'),
                value:
                    '${_agent.config.ttsTimeout.inSeconds} ${context.tr('с')}',
              ),
              V2MetaRow(
                label: context.tr('Локальный VLM предпочтителен'),
                value: _agent.config.preferLocalVlm
                    ? context.tr('Да')
                    : context.tr('Нет'),
              ),
              const SizedBox(height: 6),
              const V2InfoBanner(
                message:
                    'Локальный STT (whisper-cli) требует бинарь и модель: '
                    'переменные LAN_SYNC_WHISPER_BIN и '
                    'LAN_SYNC_WHISPER_MODEL. Облачный STT Groq/Gemini требует '
                    'ключ в SecretStore. TTS — WinRT SAPI/OneCore или Piper; '
                    'ошибки STT/TTS/экрана показываются в отчётах.',
                icon: Icons.info_outline_rounded,
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _stateLabel(BuildContext context, VoiceAgentState state) {
  switch (state) {
    case VoiceAgentState.idle:
      return context.tr('Ожидание');
    case VoiceAgentState.listening:
      return context.tr('Слушаю…');
    case VoiceAgentState.recognizing:
      return context.tr('Распознавание…');
    case VoiceAgentState.thinking:
      return context.tr('Думаю…');
    case VoiceAgentState.speaking:
      return context.tr('Говорю…');
    case VoiceAgentState.error:
      return context.tr('Ошибка');
  }
}

IconData _stateIcon(VoiceAgentState state) {
  switch (state) {
    case VoiceAgentState.idle:
      return Icons.pause_circle_outline_rounded;
    case VoiceAgentState.listening:
      return Icons.hearing_rounded;
    case VoiceAgentState.recognizing:
      return Icons.graphic_eq_rounded;
    case VoiceAgentState.thinking:
      return Icons.psychology_outlined;
    case VoiceAgentState.speaking:
      return Icons.record_voice_over_outlined;
    case VoiceAgentState.error:
      return Icons.error_outline_rounded;
  }
}

String _originLabel(BuildContext context, PttOrigin origin) {
  switch (origin) {
    case PttOrigin.desktopHotkey:
      return context.tr('ПК (Alt+Space)');
    case PttOrigin.androidButton:
      return context.tr('Android-кнопка');
    case PttOrigin.wakeWord:
      return context.tr('Wake word');
    case PttOrigin.remoteControl:
      return context.tr('Удалённое управление');
  }
}
