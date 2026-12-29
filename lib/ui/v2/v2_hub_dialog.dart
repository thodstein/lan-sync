/// Единый адаптивный хаб LAN Sync v2.0: AI-центр, помощник галереи,
/// питание ПК, Offline-First галерея, Telegram-мост, голосовой помощник и
/// модули «Экосистемы ПРО».
library;

import 'dart:math' as math;

import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'ai_center_section.dart';
import 'gallery_assistant_section.dart';
import 'offline_gallery_section.dart';
import 'power_section.dart';
import 'pro_modules_section.dart';
import 'telegram_section.dart';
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

  @override
  void initState() {
    super.initState();
    _section = widget.initialSection;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final compact = size.width < 960;
    final fullScreen = size.width < 600;
    final width = compact ? size.width : math.min(size.width - 48, 1240.0);
    final height = fullScreen
        ? size.height
        : (compact ? size.height * 0.94 : size.height * 0.9);
    final railWidth = size.width >= 1120 ? 208.0 : 92.0;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildHeader(context, compact: compact),
        if (compact) _buildCompactNav(context) else const Divider(height: 1),
        Expanded(
          child: compact
              ? _buildSection(context)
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
                            setState(() {
                              _section = V2HubSection.values[index];
                            });
                          },
                          labelType: railWidth >= 180
                              ? NavigationRailLabelType.none
                              : NavigationRailLabelType.all,
                          extended: railWidth >= 180,
                          minWidth: 72,
                          destinations: <NavigationRailDestination>[
                            for (final section in V2HubSection.values)
                              NavigationRailDestination(
                                icon: Icon(
                                  section.icon,
                                  key: Key('v2-nav-${section.name}'),
                                ),
                                label: Text(section.shortTitle),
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
                      child: Semantics(
                        container: true,
                        explicitChildNodes: true,
                        label: context.tr(_section.title),
                        child: _buildSection(context),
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
        borderRadius: BorderRadius.circular(fullScreen ? 0 : 20),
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: <Widget>[
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: scheme.primaryContainer,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Icon(
              Icons.auto_awesome_rounded,
              color: scheme.onPrimaryContainer,
              size: 21,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'LAN Sync v2.0',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                Text(
                  'AI, медиатека и автономность',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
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
                    onSelected: (_) {
                      setState(() {
                        _section = section;
                      });
                    },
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
    switch (_section) {
      case V2HubSection.aiCenter:
        return AiCenterSection(
          key: const ValueKey('v2-panel-aiCenter'),
          services: services,
        );
      case V2HubSection.galleryAssistant:
        return GalleryAssistantSection(
          key: const ValueKey('v2-panel-galleryAssistant'),
          services: services,
        );
      case V2HubSection.power:
        return PowerSection(
          key: const ValueKey('v2-panel-power'),
          services: services,
        );
      case V2HubSection.offlineGallery:
        return OfflineGallerySection(
          key: const ValueKey('v2-panel-offlineGallery'),
          services: services,
        );
      case V2HubSection.telegram:
        return TelegramSection(
          key: const ValueKey('v2-panel-telegram'),
          services: services,
        );
      case V2HubSection.voiceAgent:
        return VoiceAgentSection(
          key: const ValueKey('v2-panel-voiceAgent'),
          services: services,
        );
      case V2HubSection.proModules:
        return ProModulesSection(
          key: const ValueKey('v2-panel-proModules'),
          services: services,
        );
    }
  }
}
