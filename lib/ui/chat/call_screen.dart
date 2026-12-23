/// UI голосового звонка 2.2 по LAN: полноэкранный оверлей звонка и журнал
/// звонков.
library;

import 'dart:async';

import '../../core/utils/native_bridge.dart';
import '../../sync/chat/voice_call_service.dart';
import '../l10n_ui.dart';
import '../ui_formatters.dart';

/// Оверлей активного звонка: оборачивает [child] и показывает экран звонка
/// поверх приложения, пока сервис сообщает о текущем звонке.
class CallOverlay extends StatefulWidget {
  const CallOverlay({super.key, required this.service, required this.child});

  final VoiceCallService service;
  final Widget child;

  @override
  State<CallOverlay> createState() => _CallOverlayState();
}

class _CallOverlayState extends State<CallOverlay> {
  CallSession? _session;
  StreamSubscription<CallSession?>? _subscription;
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _session = widget.service.currentCall;
    _subscribe();
    _syncTicker();
  }

  void _subscribe() {
    _subscription = widget.service.stateStream.listen((session) {
      if (!mounted) {
        return;
      }
      setState(() => _session = session);
      _syncTicker();
    });
  }

  void _syncTicker() {
    final session = _session;
    final needsTicker =
        session != null &&
        session.phase == CallPhase.active &&
        session.connectedAt != null;
    if (needsTicker) {
      _ticker ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) {
          setState(() {});
        }
      });
    } else {
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void didUpdateWidget(covariant CallOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.service, widget.service)) {
      unawaited(_subscription?.cancel());
      _subscription = null;
      _session = widget.service.currentCall;
      _subscribe();
      _syncTicker();
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _ticker = null;
    unawaited(_subscription?.cancel());
    _subscription = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final showOverlay = session != null && session.phase != CallPhase.idle;
    return Stack(
      children: <Widget>[
        widget.child,
        if (showOverlay)
          Positioned.fill(
            key: ValueKey<String>(session.callId),
            child: _CallScreen(service: widget.service, session: session),
          ),
      ],
    );
  }
}

class _CallScreen extends StatelessWidget {
  const _CallScreen({required this.service, required this.session});

  final VoiceCallService service;
  final CallSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final peerName = session.peerName.trim().isEmpty
        ? 'Устройство'
        : session.peerName.trim();
    final statusLabel = _statusText(session);
    final errorText = (session.error ?? '').trim();
    final duration = _sessionDuration(session);
    final isActive = session.phase == CallPhase.active;
    final isEnded = session.phase == CallPhase.ended;

    return Material(
      color: scheme.surface,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[
              scheme.primaryContainer.withValues(alpha: 0.55),
              scheme.surface,
              scheme.surface,
            ],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: scheme.surface.withValues(alpha: 0.7),
                        borderRadius: BorderRadius.circular(999),
                        border: Border.all(
                          color: scheme.outlineVariant.withValues(alpha: 0.6),
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Icon(
                            Icons.lock_rounded,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'LAN Sync · E2EE-звонок',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 24),
                    CircleAvatar(
                      radius: 52,
                      backgroundColor: scheme.primaryContainer,
                      child: Icon(
                        Icons.person_rounded,
                        size: 56,
                        color: scheme.onPrimaryContainer,
                      ),
                    ),
                    const SizedBox(height: 18),
                    Text(
                      peerName,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.headlineSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      statusLabel,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (isActive && session.connectedAt != null) ...<Widget>[
                      const SizedBox(height: 10),
                      Text(
                        _formatDuration(duration),
                        style: theme.textTheme.displaySmall?.copyWith(
                          fontFeatures: const <FontFeature>[
                            FontFeature.tabularFigures(),
                          ],
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    if (isEnded && duration.inMilliseconds > 0) ...<Widget>[
                      const SizedBox(height: 8),
                      Text(
                        'Длительность: ${_formatDuration(duration)}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                    if (errorText.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: isEnded
                              ? scheme.errorContainer
                              : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Text(
                          errorText,
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: isEnded
                                ? scheme.onErrorContainer
                                : scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 28),
                    _buildActions(context, scheme),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActions(BuildContext context, ColorScheme scheme) {
    switch (session.phase) {
      case CallPhase.incomingRinging:
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 28,
          runSpacing: 16,
          children: <Widget>[
            _CallActionButton(
              icon: Icons.call_end_rounded,
              label: 'Отклонить',
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              onPressed: () => unawaited(service.rejectCall()),
            ),
            _CallActionButton(
              icon: Icons.call_rounded,
              label: 'Принять',
              backgroundColor: const Color(0xFF2E7D32),
              foregroundColor: const Color(0xFFFFFFFF),
              onPressed: () => unawaited(service.acceptCall()),
            ),
          ],
        );
      case CallPhase.outgoingRinging:
      case CallPhase.connecting:
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 28,
          runSpacing: 16,
          children: <Widget>[
            _CallActionButton(
              icon: Icons.call_end_rounded,
              label: 'Отменить',
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              onPressed: () => unawaited(service.endCall()),
            ),
          ],
        );
      case CallPhase.active:
        final androidSpeaker = NativeBridge.isAndroid;
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 20,
          runSpacing: 16,
          children: <Widget>[
            _CallActionButton(
              icon: session.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
              label: session.muted ? 'Включить микрофон' : 'Без звука',
              selected: session.muted,
              backgroundColor: session.muted
                  ? scheme.primary
                  : scheme.secondaryContainer,
              foregroundColor: session.muted
                  ? scheme.onPrimary
                  : scheme.onSecondaryContainer,
              onPressed: service.toggleMute,
            ),
            Tooltip(
              message: androidSpeaker
                  ? context.tr(
                      session.speakerOn
                          ? 'Выключить громкую связь'
                          : 'Громкая связь',
                    )
                  : context.tr('Громкая связь доступна на Android'),
              child: _CallActionButton(
                icon: session.speakerOn
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                label: 'Динамик',
                selected: session.speakerOn,
                enabled: androidSpeaker,
                backgroundColor: session.speakerOn
                    ? scheme.primary
                    : scheme.secondaryContainer,
                foregroundColor: session.speakerOn
                    ? scheme.onPrimary
                    : scheme.onSecondaryContainer,
                onPressed: () =>
                    unawaited(service.setSpeaker(!session.speakerOn)),
              ),
            ),
            _CallActionButton(
              icon: Icons.call_end_rounded,
              label: 'Завершить',
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              onPressed: () => unawaited(service.endCall()),
            ),
          ],
        );
      case CallPhase.ended:
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            FilledButton.icon(
              onPressed: service.dismissEndedCall,
              icon: const Icon(Icons.close_rounded),
              label: const Text('Закрыть'),
              style: FilledButton.styleFrom(minimumSize: const Size(180, 48)),
            ),
          ],
        );
      case CallPhase.idle:
        return const SizedBox.shrink();
    }
  }

  String _statusText(CallSession current) {
    switch (current.phase) {
      case CallPhase.outgoingRinging:
        return 'Исходящий вызов…';
      case CallPhase.incomingRinging:
        return 'Входящий звонок';
      case CallPhase.connecting:
        return 'Соединение…';
      case CallPhase.active:
        return 'Разговор';
      case CallPhase.ended:
        switch (current.outcome) {
          case CallOutcome.missed:
            return current.incoming ? 'Пропущенный звонок' : 'Нет ответа';
          case CallOutcome.rejected:
          case CallOutcome.declined:
            return 'Вызов отклонён';
          case CallOutcome.busy:
            return 'Абонент занят';
          case CallOutcome.failed:
            return 'Не удалось позвонить';
          case CallOutcome.answered:
          case CallOutcome.ended:
          case null:
            return 'Звонок завершён';
        }
      case CallPhase.idle:
        return '';
    }
  }

  Duration _sessionDuration(CallSession current) {
    final connectedAt = current.connectedAt;
    if (connectedAt == null) {
      return Duration.zero;
    }
    final end = current.endedAt ?? DateTime.now().toUtc();
    final diff = end.difference(connectedAt);
    return diff.isNegative ? Duration.zero : diff;
  }
}

class _CallActionButton extends StatelessWidget {
  const _CallActionButton({
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.backgroundColor,
    required this.foregroundColor,
    this.selected = false,
    this.enabled = true,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final Color backgroundColor;
  final Color foregroundColor;
  final bool selected;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final bg = enabled
        ? backgroundColor
        : scheme.onSurface.withValues(alpha: 0.12);
    final fg = enabled
        ? foregroundColor
        : scheme.onSurface.withValues(alpha: 0.38);
    return Semantics(
      button: true,
      enabled: enabled,
      selected: selected,
      label: context.tr(label),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Tooltip(
            message: context.tr(label),
            child: ExcludeSemantics(
              child: Material(
                color: bg,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: enabled ? onPressed : null,
                  customBorder: const CircleBorder(),
                  child: SizedBox(
                    width: 68,
                    height: 68,
                    child: Icon(icon, color: fg, size: 30),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 8),
          ExcludeSemantics(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: theme.textTheme.labelMedium?.copyWith(
                color: enabled ? scheme.onSurface : scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Диалог журнала звонков: список записей, очистка с подтверждением.
class CallHistoryDialog extends StatefulWidget {
  const CallHistoryDialog({required this.service, super.key});

  final VoiceCallService service;

  @override
  State<CallHistoryDialog> createState() => _CallHistoryDialogState();
}

class _CallHistoryDialogState extends State<CallHistoryDialog> {
  bool _loading = true;
  String? _error;
  List<CallHistoryEntry> _entries = const <CallHistoryEntry>[];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final entries = await widget.service.loadHistory();
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Не удалось загрузить журнал звонков: $error';
      });
    }
  }

  Future<void> _confirmClear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Очистить журнал звонков?'),
        content: const Text(
          'Все записи о звонках на этом устройстве будут удалены.',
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
    if (confirmed != true || !mounted) {
      return;
    }
    try {
      await widget.service.clearHistory();
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = const <CallHistoryEntry>[];
        _error = null;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = 'Не удалось очистить журнал звонков: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = (media.width - 112).clamp(280.0, 520.0).toDouble();
    final maxHeight = (media.height * 0.6).clamp(220.0, 440.0).toDouble();
    return AlertDialog(
      icon: const Icon(Icons.history_rounded),
      title: const Text('Журнал звонков'),
      content: SizedBox(width: width, child: _buildContent(context, maxHeight)),
      actions: <Widget>[
        if (!_loading && _error == null && _entries.isNotEmpty)
          TextButton.icon(
            onPressed: _confirmClear,
            icon: const Icon(Icons.delete_sweep_outlined, size: 18),
            label: const Text('Очистить журнал'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context, double maxHeight) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_loading) {
      return const SizedBox(
        height: 140,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline_rounded, size: 40, color: scheme.error),
            const SizedBox(height: 10),
            Text(
              _error!,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    if (_entries.isEmpty) {
      return SizedBox(
        height: 140,
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.call_end_rounded,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                'Звонков пока нет',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: ListView.separated(
        shrinkWrap: true,
        itemCount: _entries.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, index) {
          final entry = _entries[index];
          return _HistoryTile(entry: entry);
        },
      ),
    );
  }
}

class _HistoryTile extends StatelessWidget {
  const _HistoryTile({required this.entry});

  final CallHistoryEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final failedOutcome =
        entry.outcome == CallOutcome.missed ||
        entry.outcome == CallOutcome.rejected ||
        entry.outcome == CallOutcome.declined ||
        entry.outcome == CallOutcome.failed ||
        entry.outcome == CallOutcome.busy;
    final IconData icon;
    if (entry.outcome == CallOutcome.missed) {
      icon = Icons.call_missed_rounded;
    } else if (entry.incoming) {
      icon = Icons.call_received_rounded;
    } else {
      icon = Icons.call_made_rounded;
    }
    final iconColor = failedOutcome ? scheme.error : scheme.primary;
    final iconBackground = failedOutcome
        ? scheme.errorContainer
        : scheme.primaryContainer;
    final iconForeground = failedOutcome
        ? scheme.onErrorContainer
        : scheme.onPrimaryContainer;
    final name = entry.peerName.trim().isEmpty
        ? 'Устройство'
        : entry.peerName.trim();
    final errorText = (entry.error ?? '').trim();
    final hasDuration = entry.connectedAt != null || entry.durationMs > 0;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(vertical: 2),
      leading: CircleAvatar(
        backgroundColor: iconBackground,
        foregroundColor: iconForeground,
        child: Icon(icon, size: 20, color: iconColor),
      ),
      title: Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            formatDateTime(entry.startedAt),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (errorText.isNotEmpty)
            Text(
              errorText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
        ],
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            _outcomeLabel(entry.outcome),
            style: theme.textTheme.labelMedium?.copyWith(
              color: failedOutcome ? scheme.error : scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (hasDuration)
            Text(
              _formatDuration(Duration(milliseconds: entry.durationMs)),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ),
    );
  }

  String _outcomeLabel(CallOutcome outcome) {
    switch (outcome) {
      case CallOutcome.answered:
        return 'Отвечен';
      case CallOutcome.missed:
        return 'Пропущен';
      case CallOutcome.rejected:
      case CallOutcome.declined:
        return 'Отклонён';
      case CallOutcome.failed:
        return 'Ошибка';
      case CallOutcome.busy:
        return 'Занято';
      case CallOutcome.ended:
        return 'Завершён';
    }
  }
}

String _formatDuration(Duration duration) {
  final totalSeconds = duration.inSeconds < 0 ? 0 : duration.inSeconds;
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) {
    return '$hours:$mm:$ss';
  }
  return '$mm:$ss';
}
