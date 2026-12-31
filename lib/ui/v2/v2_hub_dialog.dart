/// Единый адаптивный хаб LAN Sync v2.0: AI-центр, помощник галереи,
/// питание ПК, Offline-First галерея, Telegram-мост, голосовой помощник,
/// модули «Экосистемы ПРО», донорские возможности и системные настройки.
library;

import 'dart:math' as math;

import '../../v2/donors/donor_feature_service.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'ai_center_section.dart';
import 'donor_section.dart';
import 'gallery_assistant_section.dart';
import 'offline_gallery_section.dart';
import 'power_section.dart';
import 'pro_modules_section.dart';
import 'system_section.dart';
import 'telegram_section.dart';
import 'v2_common.dart';
import 'voice_agent_section.dart';

/// Раздел хаба v2.0.
enum V2HubSection {
  aiCenter,
  galleryAssistant,
  power,
  offlineGallery,
  telegram,
  voiceAgent,
  proModules,
  donors,
  system,
}

extension V2HubSectionX on V2HubSection {
  String get title {
    switch (this) {
      case V2HubSection.aiCenter:
        return 'AI-центр и провайдеры';
      case V2HubSection.galleryAssistant:
        return 'AI-помощник галереи';
      case V2HubSection.power:
        return 'Питание ПК';
      case V2HubSection.offlineGallery:
        return 'Offline-First галерея';
      case V2HubSection.telegram:
        return 'Telegram-мост';
      case V2HubSection.voiceAgent:
        return 'Голосовой помощник';
      case V2HubSection.proModules:
        return 'Экосистема ПРО';
      case V2HubSection.donors:
        return 'Доноры';
      case V2HubSection.system:
        return 'Система';
    }
  }

  String get shortTitle {
    switch (this) {
      case V2HubSection.aiCenter:
        return 'AI-центр';
      case V2HubSection.galleryAssistant:
        return 'Галерея AI';
      case V2HubSection.power:
        return 'Питание ПК';
      case V2HubSection.offlineGallery:
        return 'Медиатека';
      case V2HubSection.telegram:
        return 'Telegram';
      case V2HubSection.voiceAgent:
        return 'Голос';
      case V2HubSection.proModules:
        return 'ПРО';
      case V2HubSection.donors:
        return 'Доноры';
      case V2HubSection.system:
        return 'Система';
    }
  }

  IconData get icon {
    switch (this) {
      case V2HubSection.aiCenter:
        return Icons.auto_awesome_rounded;
      case V2HubSection.galleryAssistant:
        return Icons.chat_bubble_outline_rounded;
      case V2HubSection.power:
        return Icons.power_settings_new_rounded;
      case V2HubSection.offlineGallery:
        return Icons.photo_library_outlined;
      case V2HubSection.telegram:
        return Icons.send_rounded;
      case V2HubSection.voiceAgent:
        return Icons.mic_none_rounded;
      case V2HubSection.proModules:
        return Icons.workspace_premium_outlined;
      case V2HubSection.donors:
        return Icons.handshake_outlined;
      case V2HubSection.system:
        return Icons.settings_suggest_outlined;
    }
  }
}

/// Главный диалог возможностей LAN Sync v2.0.
class V2HubDialog extends StatefulWidget {
  const V2HubDialog({
    super.key,
    required this.services,
    this.initialSection = V2HubSection.aiCenter,
  });

  final V2Services services;
  final V2HubSection initialSection;

  @override
  State<V2HubDialog> createState() => _V2HubDialogState();
}

class _V2HubDialogState extends State<V2HubDialog> {
  late V2HubSection _section;

  // Внешние намерения при переходах из донорского раздела.
  PromptTemplate? _pendingGalleryPrompt;
  SmartAlbum? _pendingGalleryAlbum;
  int _galleryRevision = 0;

  int _aiInitialTab = 0;
  int _aiRevision = 0;

  int _contentRevision = 0;

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
  }

  void _selectSection(V2HubSection section) {
    if (_section == section) {
      return;
    }
    setState(() {
      _section = section;
      // Разовая подстановка промпта/альбома не переносится на повторный вход.
      _pendingGalleryPrompt = null;
      _pendingGalleryAlbum = null;
      _contentRevision++;
    });
  }

  void _openGallery(SmartAlbum? album) {
    setState(() {
      _pendingGalleryAlbum = album;
      _pendingGalleryPrompt = null;
      _galleryRevision++;
      _aiInitialTab = 0;
      _aiRevision++;
      _section = V2HubSection.offlineGallery;
      _contentRevision++;
    });
  }

  void _openAssistant(PromptTemplate? template) {
    setState(() {
      _pendingGalleryPrompt = template;
      _pendingGalleryAlbum = null;
      _galleryRevision++;
      _aiInitialTab = 0;
      _aiRevision++;
      _section = V2HubSection.galleryAssistant;
      _contentRevision++;
    });
  }

  void _openAiModels() {
    setState(() {
      _aiInitialTab = 1;
      _aiRevision++;
      _pendingGalleryPrompt = null;
      _pendingGalleryAlbum = null;
      _galleryRevision++;
      _section = V2HubSection.aiCenter;
      _contentRevision++;
    });
  }

  void _openSystem() {
    setState(() {
      _pendingGalleryPrompt = null;
      _pendingGalleryAlbum = null;
      _section = V2HubSection.system;
      _contentRevision++;
    });
  }

  void _openProModules() {
    setState(() {
      _pendingGalleryPrompt = null;
      _pendingGalleryAlbum = null;
      _section = V2HubSection.proModules;
      _contentRevision++;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 960;
    final fullScreen = size.width < 600;
    final width = compact ? size.width : math.min(size.width - 48, 1240.0);
    final height = fullScreen
        ? size.height
        : (compact ? size.height * 0.94 : size.height * 0.92);
    final railWidth = size.width >= 1120 ? 236.0 : 92.0;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildHeader(context, compact: compact),
        if (compact) _buildCompactNav(context) else const Divider(height: 1),
        Expanded(
          child: compact
              ? Semantics(
                  container: true,
                  explicitChildNodes: true,
                  label: context.tr(_section.title),
                  child: _buildSection(context),
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    SizedBox(
                      width: railWidth,
                      child: Material(
                        color: scheme.surfaceContainerLow,
                        child: NavigationRail(
                          selectedIndex: _section.index,
                          onDestinationSelected: (index) {
                            _selectSection(V2HubSection.values[index]);
                          },
                          // Подписи показывает расширенный rail; на узком rail
                          // только иконки с tooltip, чтобы 9 разделов не
                          // переполняли высоту.
                          labelType: NavigationRailLabelType.none,
                          extended: railWidth >= 180,
                          minWidth: 72,
                          destinations: <NavigationRailDestination>[
                            for (final section in V2HubSection.values)
                              NavigationRailDestination(
                                icon: Tooltip(
                                  message: context.tr(section.title),
                                  child: Icon(
                                    section.icon,
                                    key: Key('v2-nav-${section.name}'),
                                  ),
                                ),
                                label: Text(
                                  section.shortTitle,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 4,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    const VerticalDivider(width: 1),
                    Expanded(
                      child: Container(
                        color: scheme.surface,
                        child: Semantics(
                          container: true,
                          explicitChildNodes: true,
                          label: context.tr(_section.title),
                          child: _buildSection(context),
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ],
    );

    return Dialog(
      key: const Key('v2-hub-dialog'),
      insetPadding: fullScreen
          ? EdgeInsets.zero
          : const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      backgroundColor: scheme.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(
          fullScreen ? 0 : style.dialogRadius,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        child: SizedBox(width: width, height: height, child: content),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, {required bool compact}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = V2Style.of(context);
    final dark = theme.brightness == Brightness.dark;
    final start = Color.alphaBlend(
      style.gradientStart.withValues(alpha: dark ? 0.40 : 0.30),
      scheme.surfaceContainerLow,
    );
    final end = Color.alphaBlend(
      style.gradientEnd.withValues(alpha: dark ? 0.32 : 0.22),
      scheme.surfaceContainerLow,
    );
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: <Color>[start, end],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border(
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.35),
          ),
        ),
      ),
      padding: EdgeInsets.fromLTRB(compact ? 12 : 18, 12, compact ? 4 : 10, 12),
      child: Row(
        children: <Widget>[
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: scheme.surface.withValues(alpha: dark ? 0.34 : 0.74),
              borderRadius: BorderRadius.circular(style.controlRadius + 2),
              border: Border.all(color: scheme.primary.withValues(alpha: 0.25)),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              color: scheme.primary,
              size: 23,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'LAN Sync v2.0',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'AI, медиатека и автономность',
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          IconButton(
            key: const Key('v2-hub-close'),
            tooltip: context.tr('Закрыть'),
            onPressed: () => Navigator.of(context).maybePop(),
            icon: const Icon(Icons.close_rounded),
          ),
        ],
      ),
    );
  }

  Widget _buildCompactNav(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final style = V2Style.of(context);
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(
          top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.3)),
          bottom: BorderSide(
            color: scheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        child: Row(
          children: <Widget>[
            for (final section in V2HubSection.values)
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: Semantics(
                  selected: _section == section,
                  button: true,
                  child: ChoiceChip(
                    key: Key('v2-nav-${section.name}'),
                    avatar: Icon(section.icon, size: 17),
                    label: Text(section.shortTitle),
                    selected: _section == section,
                    materialTapTargetSize: MaterialTapTargetSize.padded,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(style.chipRadius),
                    ),
                    onSelected: (_) => _selectSection(section),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildSection(BuildContext context) {
    final services = widget.services;
    final Widget child = switch (_section) {
      V2HubSection.aiCenter => AiCenterSection(
        key: ValueKey<String>('v2-ai-$_aiRevision'),
        services: services,
        initialTab: _aiInitialTab,
      ),
      V2HubSection.galleryAssistant => GalleryAssistantSection(
        key: ValueKey<String>('v2-assistant-$_galleryRevision'),
        services: services,
        initialPrompt: _pendingGalleryPrompt?.prompt,
      ),
      V2HubSection.power => PowerSection(services: services),
      V2HubSection.offlineGallery => OfflineGallerySection(
        key: ValueKey<String>('v2-gallery-$_galleryRevision'),
        services: services,
        initialAlbum: _pendingGalleryAlbum,
      ),
      V2HubSection.telegram => TelegramSection(services: services),
      V2HubSection.voiceAgent => VoiceAgentSection(services: services),
      V2HubSection.proModules => ProModulesSection(services: services),
      V2HubSection.donors => DonorSection(
        services: services,
        onOpenGallery: _openGallery,
        onOpenAssistant: _openAssistant,
        onOpenAiModels: _openAiModels,
        onOpenSystem: _openSystem,
        onOpenProModules: _openProModules,
      ),
      V2HubSection.system => SystemSection(services: services),
    };
    final reduceMotion = v2ReduceMotion(context);
    final duration = reduceMotion
        ? Duration.zero
        : V2Style.of(context).motionFast;
    return KeyedSubtree(
      key: ValueKey<String>('v2-panel-${_section.name}'),
      child: AnimatedSwitcher(
        duration: duration,
        reverseDuration: duration,
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (widget, animation) {
          if (reduceMotion) {
            return widget;
          }
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0, 0.015),
                end: Offset.zero,
              ).animate(animation),
              child: widget,
            ),
          );
        },
        child: KeyedSubtree(
          key: ValueKey<String>(
            'v2-content-${_section.name}-$_contentRevision',
          ),
          child: child,
        ),
      ),
    );
  }
}
