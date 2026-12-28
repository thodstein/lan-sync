/// UI видеозвонка 1:1 (WebRTC/DTLS-SRTP): полноэкранный оверлей, PiP-
/// сворачивание, управление камерой/микрофоном/динамиком и журнал звонков.
///
/// Импорт UI — только через `../l10n_ui.dart`; все статические русские строки
/// используют ключи, уже присутствующие в словарях en/de/es.
library;

import 'dart:async';

import '../../sync/chat/video_call_service.dart';
import '../../sync/chat/voice_call_service.dart'
    show CallHistoryEntry, CallKind, CallOutcome;
import '../../sync/chat/webrtc_gateway.dart'
    show WebRtcMediaStream, WebRtcVideoSink;
import '../l10n_ui.dart';
import '../ui_formatters.dart';

/// Оверлей видеозвонка: оборачивает [child] и показывает входящий/активный
/// звонок или компактный PiP-виджет поверх приложения.
class VideoCallOverlay extends StatefulWidget {
  const VideoCallOverlay({
    super.key,
    required this.service,
    required this.child,
  });

  final VideoCallService service;
  final Widget child;

  @override
  State<VideoCallOverlay> createState() => _VideoCallOverlayState();
}

class _VideoCallOverlayState extends State<VideoCallOverlay> {
  VideoCallSession? _session;
  StreamSubscription<VideoCallSession?>? _subscription;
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
        session.phase == VideoCallPhase.active &&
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
  void didUpdateWidget(covariant VideoCallOverlay oldWidget) {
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

  Future<void> _openHistory() async {
    await showDialog<void>(
      context: context,
      builder: (_) => VideoCallHistoryDialog(service: widget.service),
    );
  }

  @override
  Widget build(BuildContext context) {
    final session = _session;
    final showOverlay = session != null && session.phase != VideoCallPhase.idle;
    final showPip =
        showOverlay &&
        session.minimized &&
        session.phase != VideoCallPhase.ended;
    return Stack(
      children: <Widget>[
        widget.child,
        if (showPip)
          Positioned(
            top: 0,
            right: 0,
            child: SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: _VideoPipCard(service: widget.service, session: session),
              ),
            ),
          )
        else if (showOverlay)
          Positioned.fill(
            key: ValueKey<String>('video-call-${session.callId}'),
            child: _VideoCallScreen(
              service: widget.service,
              session: session,
              onOpenHistory: _openHistory,
            ),
          ),
      ],
    );
  }
}

class _VideoPipCard extends StatelessWidget {
  const _VideoPipCard({required this.service, required this.session});

  final VideoCallService service;
  final VideoCallSession session;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final peerName = session.peerName.trim().isEmpty
        ? 'Устройство'
        : session.peerName.trim();
    final duration = _sessionDuration(session);
    return Material(
      key: const ValueKey<String>('video-call-pip'),
      color: scheme.surfaceContainerHigh,
      elevation: 8,
      borderRadius: BorderRadius.circular(16),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: service.toggleMinimize,
        child: Container(
          width: 216,
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                children: <Widget>[
                  CircleAvatar(
                    radius: 16,
                    backgroundColor: scheme.primaryContainer,
                    child: Icon(
                      Icons.videocam_rounded,
                      size: 18,
                      color: scheme.onPrimaryContainer,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          peerName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        Text(
                          _statusText(session),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.primary,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (session.phase == VideoCallPhase.active &&
                  session.connectedAt != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4, left: 40),
                  child: Text(
                    _formatCallDuration(duration),
                    key: const ValueKey<String>('video-pip-timer'),
                    style: theme.textTheme.labelLarge?.copyWith(
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: <Widget>[
                  IconButton(
                    key: const ValueKey<String>('video-restore'),
                    tooltip: context.tr('Показать'),
                    onPressed: service.toggleMinimize,
                    icon: const Icon(Icons.open_in_full_rounded),
                  ),
                  IconButton(
                    key: const ValueKey<String>('video-pip-end'),
                    tooltip: context.tr('Завершить'),
                    onPressed: () => unawaited(service.endCall()),
                    icon: Icon(Icons.call_end_rounded, color: scheme.error),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _VideoCallScreen extends StatelessWidget {
  const _VideoCallScreen({
    required this.service,
    required this.session,
    required this.onOpenHistory,
  });

  final VideoCallService service;
  final VideoCallSession session;
  final Future<void> Function() onOpenHistory;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasVideoStage =
        session.phase == VideoCallPhase.active ||
        session.phase == VideoCallPhase.connecting;
    return Material(
      color: scheme.surface,
      child: SafeArea(
        child: Column(
          children: <Widget>[
            _buildTopBar(context, scheme),
            Expanded(
              child: hasVideoStage
                  ? _buildVideoStage(context, scheme)
                  : _buildRingingStage(context, scheme),
            ),
            _buildBottomPanel(context, scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    final isEnded = session.phase == VideoCallPhase.ended;
    final routeLabel = session.route == VideoCallRoute.lan ? 'LAN' : 'TURN';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 4),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(999),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Icon(Icons.lock_rounded, size: 14, color: scheme.primary),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          'LAN Sync · E2EE-звонок',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                Tooltip(
                  message: context.tr('Сеть'),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: session.route == VideoCallRoute.lan
                          ? scheme.tertiaryContainer
                          : scheme.secondaryContainer,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      routeLabel,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: session.route == VideoCallRoute.lan
                            ? scheme.onTertiaryContainer
                            : scheme.onSecondaryContainer,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const ValueKey<String>('video-history'),
            tooltip: context.tr('Журнал звонков'),
            onPressed: () => unawaited(onOpenHistory()),
            icon: const Icon(Icons.history_rounded),
          ),
          if (!isEnded)
            IconButton(
              key: const ValueKey<String>('video-minimize'),
              tooltip: context.tr('Скрыть'),
              onPressed: service.toggleMinimize,
              icon: const Icon(Icons.picture_in_picture_alt_rounded),
            ),
        ],
      ),
    );
  }

  Widget _buildVideoStage(BuildContext context, ColorScheme scheme) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            ColoredBox(
              color: const Color(0xFF0B1215),
              child: _VideoSurface(
                key: const ValueKey<String>('video-remote-surface'),
                service: service,
                local: false,
                mirror: false,
                placeholder: const _VideoPlaceholder(
                  key: ValueKey<String>('video-remote-placeholder'),
                  icon: Icons.person_rounded,
                ),
              ),
            ),
            Positioned(
              top: 12,
              right: 12,
              width: 96,
              height: 128,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: const Color(0xFF1B2A2F),
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                  child: Stack(
                    fit: StackFit.expand,
                    children: <Widget>[
                      _VideoSurface(
                        key: const ValueKey<String>('video-local-surface'),
                        service: service,
                        local: true,
                        mirror: session.frontCamera,
                        placeholder: _VideoPlaceholder(
                          key: const ValueKey<String>(
                            'video-local-placeholder',
                          ),
                          icon: session.cameraEnabled
                              ? Icons.videocam_rounded
                              : Icons.videocam_off_rounded,
                        ),
                      ),
                      if (session.cameraEnabled &&
                          session.phase == VideoCallPhase.active)
                        Positioned(
                          right: 4,
                          bottom: 4,
                          child: Material(
                            color: const Color(0x99000000),
                            shape: const CircleBorder(),
                            clipBehavior: Clip.antiAlias,
                            child: IconButton(
                              key: const ValueKey<String>(
                                'video-switch-camera',
                              ),
                              tooltip: context.tr('Видео'),
                              onPressed: () =>
                                  unawaited(service.switchCamera()),
                              icon: const Icon(
                                Icons.switch_video_rounded,
                                size: 18,
                                color: Color(0xFFFFFFFF),
                              ),
                              constraints: const BoxConstraints(
                                minWidth: 36,
                                minHeight: 36,
                              ),
                              padding: EdgeInsets.zero,
                              visualDensity: VisualDensity.compact,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildRingingStage(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    final peerName = _displayPeerName(session);
    final errorText = (session.error ?? '').trim();
    final duration = _sessionDuration(session);
    final isEnded = session.phase == VideoCallPhase.ended;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            CircleAvatar(
              radius: 46,
              backgroundColor: scheme.primaryContainer,
              child: Icon(
                isEnded ? Icons.videocam_off_rounded : Icons.person_rounded,
                size: 48,
                color: scheme.onPrimaryContainer,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              peerName,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _statusText(session),
              textAlign: TextAlign.center,
              style: theme.textTheme.titleMedium?.copyWith(
                color: scheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
            if (isEnded && duration.inMilliseconds > 0) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                'Длительность: ${_formatCallDuration(duration)}',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
            if (isEnded && errorText.isNotEmpty) ...<Widget>[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: scheme.errorContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  errorText,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildBottomPanel(BuildContext context, ColorScheme scheme) {
    final theme = Theme.of(context);
    final peerName = _displayPeerName(session);
    final errorText = (session.error ?? '').trim();
    final duration = _sessionDuration(session);
    final showHeader =
        session.phase == VideoCallPhase.active ||
        session.phase == VideoCallPhase.connecting;
    final showActiveError =
        errorText.isNotEmpty && session.phase != VideoCallPhase.ended;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.55,
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 6, 12, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (showHeader) ...<Widget>[
              Text(
                peerName,
                textAlign: TextAlign.center,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                _statusText(session),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (session.phase == VideoCallPhase.active &&
                  session.connectedAt != null) ...<Widget>[
                const SizedBox(height: 4),
                Text(
                  _formatCallDuration(duration),
                  key: const ValueKey<String>('video-call-timer'),
                  style: theme.textTheme.headlineSmall?.copyWith(
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
            if (showActiveError) ...<Widget>[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Text(
                  errorText,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            _buildActions(context, scheme),
          ],
        ),
      ),
    );
  }

  Widget _buildActions(BuildContext context, ColorScheme scheme) {
    switch (session.phase) {
      case VideoCallPhase.incomingRinging:
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 24,
          runSpacing: 12,
          children: <Widget>[
            _VideoCallActionButton(
              key: const ValueKey<String>('video-reject'),
              icon: Icons.call_end_rounded,
              label: 'Отклонить',
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              onPressed: () => unawaited(service.rejectCall()),
            ),
            _VideoCallActionButton(
              key: const ValueKey<String>('video-accept'),
              icon: Icons.videocam_rounded,
              label: 'Принять',
              backgroundColor: const Color(0xFF2E7D32),
              foregroundColor: const Color(0xFFFFFFFF),
              onPressed: () => unawaited(service.acceptCall()),
            ),
          ],
        );
      case VideoCallPhase.outgoingRinging:
      case VideoCallPhase.connecting:
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 24,
          runSpacing: 12,
          children: <Widget>[
            _VideoCallActionButton(
              key: const ValueKey<String>('video-end'),
              icon: Icons.call_end_rounded,
              label: 'Отменить',
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              onPressed: () => unawaited(service.endCall()),
            ),
          ],
        );
      case VideoCallPhase.active:
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 14,
          runSpacing: 10,
          children: <Widget>[
            _VideoCallActionButton(
              key: const ValueKey<String>('video-mute'),
              icon: session.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
              label: session.muted ? 'Включить микрофон' : 'Без звука',
              selected: session.muted,
              backgroundColor: session.muted
                  ? scheme.primary
                  : scheme.secondaryContainer,
              foregroundColor: session.muted
                  ? scheme.onPrimary
                  : scheme.onSecondaryContainer,
              onPressed: () => unawaited(service.toggleMute()),
            ),
            _VideoCallActionButton(
              key: const ValueKey<String>('video-camera'),
              icon: session.cameraEnabled
                  ? Icons.videocam_rounded
                  : Icons.videocam_off_rounded,
              label: 'Видео',
              selected: !session.cameraEnabled,
              backgroundColor: session.cameraEnabled
                  ? scheme.secondaryContainer
                  : scheme.primary,
              foregroundColor: session.cameraEnabled
                  ? scheme.onSecondaryContainer
                  : scheme.onPrimary,
              onPressed: () =>
                  unawaited(service.setCameraEnabled(!session.cameraEnabled)),
            ),
            Tooltip(
              message: context.tr(
                session.speakerOn ? 'Выключить громкую связь' : 'Громкая связь',
              ),
              child: _VideoCallActionButton(
                key: const ValueKey<String>('video-speaker'),
                icon: session.speakerOn
                    ? Icons.volume_up_rounded
                    : Icons.volume_off_rounded,
                label: 'Динамик',
                selected: session.speakerOn,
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
            _VideoCallActionButton(
              key: const ValueKey<String>('video-end'),
              icon: Icons.call_end_rounded,
              label: 'Завершить',
              backgroundColor: scheme.error,
              foregroundColor: scheme.onError,
              onPressed: () => unawaited(service.endCall()),
            ),
          ],
        );
      case VideoCallPhase.ended:
        return Wrap(
          alignment: WrapAlignment.center,
          spacing: 14,
          runSpacing: 12,
          children: <Widget>[
            if (session.permissionDenied)
              FilledButton.tonalIcon(
                key: const ValueKey<String>('video-settings'),
                onPressed: () => unawaited(service.openPermissionSettings()),
                icon: const Icon(Icons.settings_rounded),
                label: const Text('Настройки'),
              ),
            FilledButton.icon(
              key: const ValueKey<String>('video-close'),
              onPressed: service.dismissEndedCall,
              icon: const Icon(Icons.close_rounded),
              label: const Text('Закрыть'),
              style: FilledButton.styleFrom(minimumSize: const Size(160, 48)),
            ),
          ],
        );
      case VideoCallPhase.idle:
        return const SizedBox.shrink();
    }
  }
}

class _VideoPlaceholder extends StatelessWidget {
  const _VideoPlaceholder({super.key, required this.icon});

  final IconData icon;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: CircleAvatar(
        radius: 28,
        backgroundColor: scheme.surfaceContainerHighest.withValues(alpha: 0.7),
        child: Icon(icon, size: 30, color: scheme.onSurfaceVariant),
      ),
    );
  }
}

/// Видео-поверхность, создающая [WebRtcVideoSink] только через сервис.
///
/// В реальном приложении шлюз возвращает рендерер `flutter_webrtc`, в тестах —
/// fake-заглушку без platform channels; при отсутствии потока показывается
/// [placeholder].
class _VideoSurface extends StatefulWidget {
  const _VideoSurface({
    super.key,
    required this.service,
    required this.local,
    required this.mirror,
    required this.placeholder,
  });

  final VideoCallService service;
  final bool local;
  final bool mirror;
  final Widget placeholder;

  @override
  State<_VideoSurface> createState() => _VideoSurfaceState();
}

class _VideoSurfaceState extends State<_VideoSurface> {
  WebRtcVideoSink? _sink;
  StreamSubscription<VideoCallSession?>? _subscription;
  WebRtcMediaStream? _boundStream;
  bool _disposed = false;

  @override
  void initState() {
    super.initState();
    _subscription = widget.service.stateStream.listen((_) => _syncStream());
    unawaited(_initializeSink());
  }

  Future<void> _initializeSink() async {
    final sink = widget.service.createVideoSink();
    if (sink == null) {
      return;
    }
    try {
      await sink.initialize();
    } catch (_) {
      // Рендерер недоступен — останется placeholder.
    }
    if (_disposed) {
      try {
        await sink.dispose();
      } catch (_) {}
      return;
    }
    _sink = sink;
    _syncStream();
    if (mounted) {
      setState(() {});
    }
  }

  void _syncStream() {
    final sink = _sink;
    if (sink == null) {
      return;
    }
    final stream = widget.local
        ? widget.service.localStream
        : widget.service.remoteStream;
    if (identical(stream, _boundStream)) {
      return;
    }
    _boundStream = stream;
    sink.bind(stream);
    if (mounted) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    _subscription = null;
    final sink = _sink;
    _sink = null;
    _boundStream = null;
    if (sink != null) {
      unawaited(sink.dispose());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sink = _sink;
    final hasStream = widget.local
        ? widget.service.localStream != null
        : widget.service.remoteStream != null;
    if (sink == null || !hasStream || _boundStream == null) {
      return widget.placeholder;
    }
    return sink.buildView(mirror: widget.mirror);
  }
}

class _VideoCallActionButton extends StatelessWidget {
  const _VideoCallActionButton({
    super.key,
    required this.icon,
    required this.label,
    required this.onPressed,
    required this.backgroundColor,
    required this.foregroundColor,
    this.selected = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onPressed;
  final Color backgroundColor;
  final Color foregroundColor;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Semantics(
      button: true,
      selected: selected,
      label: context.tr(label),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Tooltip(
            message: context.tr(label),
            child: ExcludeSemantics(
              child: Material(
                color: backgroundColor,
                shape: const CircleBorder(),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onPressed,
                  customBorder: const CircleBorder(),
                  child: SizedBox(
                    width: 62,
                    height: 62,
                    child: Icon(icon, color: foregroundColor, size: 28),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 6),
          ExcludeSemantics(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 92),
              child: Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurface,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Диалог журнала звонков (общий `call_history`, видеозаписи помечены иконкой).
class VideoCallHistoryDialog extends StatefulWidget {
  const VideoCallHistoryDialog({required this.service, super.key});

  final VideoCallService service;

  @override
  State<VideoCallHistoryDialog> createState() => _VideoCallHistoryDialogState();
}

class _VideoCallHistoryDialogState extends State<VideoCallHistoryDialog> {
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
        _error = '$error';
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
        _error = '$error';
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
                Icons.videocam_off_rounded,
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
        itemBuilder: (context, index) =>
            _VideoHistoryTile(entry: _entries[index]),
      ),
    );
  }
}

class _VideoHistoryTile extends StatelessWidget {
  const _VideoHistoryTile({required this.entry});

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
    } else if (entry.kind == CallKind.video) {
      icon = Icons.videocam_rounded;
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
              _formatCallDuration(Duration(milliseconds: entry.durationMs)),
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

String _displayPeerName(VideoCallSession session) {
  final trimmed = session.peerName.trim();
  return trimmed.isEmpty ? 'Устройство' : trimmed;
}

String _statusText(VideoCallSession session) {
  switch (session.phase) {
    case VideoCallPhase.outgoingRinging:
      return 'Исходящий вызов…';
    case VideoCallPhase.incomingRinging:
      return 'Входящий звонок';
    case VideoCallPhase.connecting:
      return 'Соединение…';
    case VideoCallPhase.active:
      return 'Разговор';
    case VideoCallPhase.ended:
      switch (session.outcome) {
        case VideoCallOutcome.missed:
          return session.incoming ? 'Пропущенный звонок' : 'Нет ответа';
        case VideoCallOutcome.rejected:
        case VideoCallOutcome.declined:
          return 'Вызов отклонён';
        case VideoCallOutcome.busy:
          return 'Абонент занят';
        case VideoCallOutcome.failed:
          return 'Не удалось позвонить';
        case VideoCallOutcome.answered:
        case VideoCallOutcome.ended:
        case null:
          return 'Звонок завершён';
      }
    case VideoCallPhase.idle:
      return '';
  }
}

Duration _sessionDuration(VideoCallSession session) {
  final connectedAt = session.connectedAt;
  if (connectedAt == null) {
    return Duration.zero;
  }
  final end = session.endedAt ?? DateTime.now().toUtc();
  final diff = end.difference(connectedAt);
  return diff.isNegative ? Duration.zero : diff;
}

String _formatCallDuration(Duration duration) {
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
