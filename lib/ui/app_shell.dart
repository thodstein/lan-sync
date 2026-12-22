/// Корневая оболочка: экран блокировки или адаптивная навигация Material 3.
library;

import 'dart:async';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'l10n_ui.dart';

import '../core/database/app_database.dart';
import '../core/models/enums.dart';
import '../core/utils/native_bridge.dart';
import 'auth/lock_screen.dart';
import 'chat/chat_screen.dart';
import 'dashboard/dashboard_screen.dart';
import 'logs/logs_screen.dart';
import 'providers.dart';
import 'search/command_palette.dart';
import 'settings/categories_screen.dart';
import 'settings/devices_security_screen.dart';
import 'vault_ui/passwords_contacts_screen.dart';
import 'widgets/onboarding_dialog.dart';
import 'widgets/reauth_dialog.dart';

class _NavDestination {
  const _NavDestination({
    required this.icon,
    required this.selectedIcon,
    required this.label,
    required this.shortLabel,
  });

  final IconData icon;
  final IconData selectedIcon;
  final String label;
  final String shortLabel;
}

const List<_NavDestination> _destinations = <_NavDestination>[
  _NavDestination(
    icon: Icons.dashboard_outlined,
    selectedIcon: Icons.dashboard_rounded,
    label: 'Дашборд',
    shortLabel: 'Дашборд',
  ),
  _NavDestination(
    icon: Icons.folder_copy_outlined,
    selectedIcon: Icons.folder_copy_rounded,
    label: 'Категории и папки',
    shortLabel: 'Категории',
  ),
  _NavDestination(
    icon: Icons.key_outlined,
    selectedIcon: Icons.key_rounded,
    label: 'Пароли и контакты',
    shortLabel: 'Пароли',
  ),
  _NavDestination(
    icon: Icons.forum_outlined,
    selectedIcon: Icons.forum_rounded,
    label: 'Чат',
    shortLabel: 'Чат',
  ),
  _NavDestination(
    icon: Icons.devices_outlined,
    selectedIcon: Icons.devices_rounded,
    label: 'Устройства и безопасность',
    shortLabel: 'Устройства',
  ),
  _NavDestination(
    icon: Icons.receipt_long_outlined,
    selectedIcon: Icons.receipt_long_rounded,
    label: 'Журнал',
    shortLabel: 'Журнал',
  ),
];

/// Корневой виджет: показывает LockScreen при блокировке, иначе AppShell.
class LanSyncRoot extends ConsumerWidget {
  const LanSyncRoot({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final asyncState = ref.watch(authStateProvider);
    final auth = ref.read(appServicesProvider).auth;
    final state = asyncState.asData?.value ?? auth.state;
    if (state.initializing) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        // Горячие клавиши Windows/desktop: Ctrl+R — синхронизировать,
        // Ctrl+P — пауза/возобновить, Ctrl+L — заблокировать.
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          unawaited(ref.read(appServicesProvider).engine.syncNow());
        },
        const SingleActivator(LogicalKeyboardKey.keyP, control: true): () {
          final services = ref.read(appServicesProvider);
          services.engine.togglePause();
          if (services.isWindows) {
            unawaited(services.trayService.setPaused(services.engine.isPaused));
          }
        },
        const SingleActivator(LogicalKeyboardKey.keyL, control: true): () {
          ref.read(appServicesProvider).auth.lock();
        },
        const SingleActivator(LogicalKeyboardKey.keyK, control: true): () {
          final services = ref.read(appServicesProvider);
          if (services.auth.state.isLocked) {
            return;
          }
          unawaited(showCommandPalette(context, ref));
        },
      },
      child: Focus(
        autofocus: true,
        child: DropTarget(
          onDragDone: (detail) {
            final paths = detail.files
                .map((file) => file.path)
                .where((path) => path.trim().isNotEmpty)
                .toList(growable: false);
            if (paths.isEmpty) {
              return;
            }
            final services = ref.read(appServicesProvider);
            unawaited(() async {
              try {
                final added = await services.engine.handleSharedFiles(
                  paths,
                  senderHint: 'Drag-and-drop',
                );
                if (!context.mounted) {
                  return;
                }
                final messenger = ScaffoldMessenger.maybeOf(context);
                messenger
                  ?..hideCurrentSnackBar()
                  ..showSnackBar(
                    SnackBar(
                      content: Text(
                        added > 0
                            ? 'Файлов добавлено перетаскиванием: $added. Запущена отправка на сопряжённое устройство.'
                            : 'Не удалось добавить файлы: проверьте путь и права доступа.',
                      ),
                    ),
                  );
              } catch (error) {
                if (context.mounted) {
                  ScaffoldMessenger.maybeOf(context)
                    ?..hideCurrentSnackBar()
                    ..showSnackBar(
                      SnackBar(content: Text('Ошибка drag-and-drop: $error')),
                    );
                }
              }
            }());
          },
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 220),
            child: state.isLocked
                ? const LockScreen(key: ValueKey<String>('lock-screen'))
                : const AppShell(key: ValueKey<String>('app-shell')),
          ),
        ),
      ),
    );
  }
}

class AppShell extends ConsumerStatefulWidget {
  const AppShell({super.key});

  @override
  ConsumerState<AppShell> createState() => _AppShellState();
}

class _AppShellState extends ConsumerState<AppShell>
    with WidgetsBindingObserver {
  bool _vaultUnlocked = false;
  bool _reauthInProgress = false;

  /// Вкладки, которые уже открывались: остальные не строим, пока их не
  /// выберут, — так состояние экранов сохраняется при переключении, но
  /// неиспользуемые разделы не создают фоновой нагрузки.
  final Set<int> _visitedTabs = <int>{0};

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      // Автопроверка обновлений после разблокировки (не чаще раза в 6 часов).
      unawaited(ref.read(appServicesProvider).update.maybeAutoCheck());
      unawaited(_maybeShowOnboarding());
      unawaited(_consumeLaunchAction());
    });
  }

  Future<void> _consumeLaunchAction() async {
    final action = await NativeBridge.consumeLaunchAction();
    if (!mounted || action == null) {
      return;
    }
    if (action == 'clipboard') {
      ref.read(selectedTabProvider.notifier).select(0);
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text(
              'LAN Sync Clipboard: карточка общего буфера находится на дашборде.',
            ),
          ),
        );
    }
  }

  Future<void> _maybeShowOnboarding() async {
    final services = ref.read(appServicesProvider);
    final seen = await services.db.getKv(
      KvKeys.onboardingSeen,
      defaultValue: 'false',
    );
    if (seen == 'true' || !mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => const OnboardingDialog(),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final services = ref.read(appServicesProvider);
    services.auth.handleLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      // На Android 15 dataSync-служба может быть остановлена системой по
      // 6-часовому лимиту; возврат приложения в foreground сбрасывает таймер
      // и заново запускает постоянное уведомление.
      if (services.isAndroid) {
        unawaited(services.backgroundService.start());
      }
      unawaited(services.autoSync.tick());
    }
  }

  Future<void> _onSelect(int index) async {
    if (index == 3) {
      // Открыт чат — сбрасываем счётчик непрочитанных сообщений.
      unawaited(ref.read(appServicesProvider).db.setKv(KvKeys.chatUnread, '0'));
    }
    if (index == 2 && !_vaultUnlocked) {
      if (_reauthInProgress) {
        return;
      }
      // Повторная биометрическая/PIN-проверка перед открытием раздела «Пароли».
      _reauthInProgress = true;
      bool ok = false;
      try {
        ok = await requireReauth(
          context,
          ref,
          reason:
              'Подтвердите личность, чтобы открыть раздел «Пароли и контакты»',
        );
      } finally {
        _reauthInProgress = false;
      }
      if (!ok || !mounted) {
        return;
      }
      setState(() {
        _vaultUnlocked = true;
      });
      ref.read(selectedTabProvider.notifier).select(2);
      return;
    }
    if (index != 2) {
      _vaultUnlocked = false;
    }
    ref.read(selectedTabProvider.notifier).select(index);
  }

  Widget _buildScreen(int selectedIndex) {
    switch (selectedIndex) {
      case 0:
        return const DashboardScreen();
      case 1:
        return const CategoriesScreen();
      case 2:
        return const PasswordsContactsScreen();
      case 3:
        return const ChatScreen();
      case 4:
        return const DevicesSecurityScreen();
      default:
        return const LogsScreen();
    }
  }

  void _lockNow() {
    ref.read(appServicesProvider).auth.lock();
  }

  void _togglePause() {
    final services = ref.read(appServicesProvider);
    services.engine.togglePause();
    if (services.isWindows) {
      unawaited(services.trayService.setPaused(services.engine.isPaused));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final services = ref.read(appServicesProvider);
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= 760;
    final extended = width >= 1080;
    final engineAsync = ref.watch(engineStateProvider);
    final snapshot = engineAsync.asData?.value ?? services.engine.snapshot;
    final chatUnread = ref.watch(chatUnreadProvider).asData?.value ?? 0;
    final selectedIndex = ref.watch(selectedTabProvider);
    Widget navIcon(IconData icon, int index) {
      if (index == 3 && chatUnread > 0) {
        return Badge(
          label: Text(chatUnread > 99 ? '99+' : '$chatUnread'),
          child: Icon(icon),
        );
      }
      return Icon(icon);
    }

    _visitedTabs.add(selectedIndex);
    final screen = IndexedStack(
      index: selectedIndex,
      children: <Widget>[
        for (var i = 0; i < _destinations.length; i++)
          _visitedTabs.contains(i) ? _buildScreen(i) : const SizedBox.shrink(),
      ],
    );

    if (isDesktop) {
      return Scaffold(
        body: SafeArea(
          child: Row(
            children: <Widget>[
              NavigationRail(
                selectedIndex: selectedIndex,
                onDestinationSelected: _onSelect,
                extended: extended,
                minWidth: 76,
                labelType: extended ? null : NavigationRailLabelType.all,
                leading: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      CircleAvatar(
                        backgroundColor: theme.colorScheme.primaryContainer,
                        child: Icon(
                          Icons.sync_lock_rounded,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 8),
                      IconButton(
                        tooltip: context.tr('Поиск и действия (Ctrl+K)'),
                        onPressed: () =>
                            unawaited(showCommandPalette(context, ref)),
                        icon: const Icon(Icons.search_rounded),
                      ),
                    ],
                  ),
                ),
                destinations: <NavigationRailDestination>[
                  for (var i = 0; i < _destinations.length; i++)
                    NavigationRailDestination(
                      icon: Tooltip(
                        message: context.tr(_destinations[i].label),
                        child: navIcon(_destinations[i].icon, i),
                      ),
                      selectedIcon: navIcon(_destinations[i].selectedIcon, i),
                      label: Text(_destinations[i].label),
                    ),
                ],
                trailing: Expanded(
                  child: Align(
                    alignment: Alignment.bottomCenter,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          IconButton(
                            tooltip: context.tr(
                              snapshot.paused ? 'Возобновить' : 'Пауза',
                            ),
                            onPressed: _togglePause,
                            icon: Icon(
                              snapshot.paused
                                  ? Icons.play_arrow_rounded
                                  : Icons.pause_rounded,
                            ),
                          ),
                          IconButton(
                            tooltip: context.tr('Заблокировать'),
                            onPressed: _lockNow,
                            icon: const Icon(Icons.lock_outline_rounded),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 1240),
                    child: screen,
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(context.tr(_destinations[selectedIndex].label)),
            Text(
              '${snapshot.phase.label}${snapshot.peerName == null ? '' : ' · ${snapshot.peerName}'}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: <Widget>[
          IconButton(
            tooltip: context.tr('Поиск и действия'),
            onPressed: () => unawaited(showCommandPalette(context, ref)),
            icon: const Icon(Icons.search_rounded),
          ),
          IconButton(
            tooltip: context.tr(snapshot.paused ? 'Возобновить' : 'Пауза'),
            onPressed: _togglePause,
            icon: Icon(
              snapshot.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
            ),
          ),
          IconButton(
            tooltip: context.tr('Заблокировать'),
            onPressed: _lockNow,
            icon: const Icon(Icons.lock_outline_rounded),
          ),
        ],
      ),
      body: SafeArea(top: false, bottom: false, child: screen),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: _onSelect,
        destinations: <NavigationDestination>[
          for (var i = 0; i < _destinations.length; i++)
            NavigationDestination(
              icon: navIcon(_destinations[i].icon, i),
              selectedIcon: navIcon(_destinations[i].selectedIcon, i),
              label: context.tr(_destinations[i].shortLabel),
              tooltip: context.tr(_destinations[i].label),
            ),
        ],
      ),
    );
  }
}
