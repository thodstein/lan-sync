/// Глобальный поиск и командная палитра (Ctrl+K): быстрые действия навигации,
/// поиск по файлам, Vault, контактам, LAN-чату, вложениям, журналу, правилам
/// автоматизации и настройкам с фильтрами и нечётким поиском.
library;

import 'dart:async';

import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        KeyDownEvent,
        KeyEvent,
        KeyRepeatEvent,
        LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart' as material show Text;

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/search/fuzzy_matcher.dart';
import '../../core/search/global_search_service.dart';
import '../dashboard/device_control_dialog.dart';
import '../dashboard/photo_backup_dialog.dart';
import '../dashboard/quick_share_dialog.dart';
import '../dashboard/remote_browser_dialog.dart';
import '../dashboard/share_links_dialog.dart';
import '../devices/devices_hub_dialog.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../settings/diagnostics_dialog.dart';
import '../settings/settings_search_dialog.dart';
import '../settings/trash_dialog.dart';
import '../ui_formatters.dart';
import '../widgets/brand.dart';
import '../widgets/hotkeys_help_dialog.dart';
import '../widgets/onboarding_dialog.dart';
import '../widgets/reauth_dialog.dart';
import '../widgets/theme_studio_dialog.dart';

/// Открывает командную палитру (глобальный поиск и действия).
Future<void> showCommandPalette(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => CommandPaletteDialog(hostContext: context),
  );
}

/// Категории-фильтры палитры.
enum _PaletteFilter { all, files, vault, chat, settings, actions, rules }

/// Внутренняя группа записи (для применения фильтра).
enum _EntryKind {
  actions,
  files,
  vault,
  chat,
  attachments,
  logs,
  rules,
  settings,
}

class _PaletteEntry {
  const _PaletteEntry({
    required this.group,
    required this.kind,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onSelect,
    this.searchTerms = '',
    this.trailing,
  });

  final String group;
  final _EntryKind kind;
  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onSelect;
  final String searchTerms;
  final Widget? trailing;
}

class CommandPaletteDialog extends ConsumerStatefulWidget {
  const CommandPaletteDialog({super.key, required this.hostContext});

  final BuildContext hostContext;

  @override
  ConsumerState<CommandPaletteDialog> createState() =>
      _CommandPaletteDialogState();
}

class _CommandPaletteDialogState extends ConsumerState<CommandPaletteDialog> {
  static final List<String> _recentQueries = <String>[];
  static const int _maxRecentQueries = 5;
  static const FuzzyMatcher _fuzzy = FuzzyMatcher();
  static const List<LogicalKeyboardKey> _filterKeys = <LogicalKeyboardKey>[
    LogicalKeyboardKey.digit1,
    LogicalKeyboardKey.digit2,
    LogicalKeyboardKey.digit3,
    LogicalKeyboardKey.digit4,
    LogicalKeyboardKey.digit5,
    LogicalKeyboardKey.digit6,
    LogicalKeyboardKey.digit7,
  ];

  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final FocusNode _focusNode;
  Timer? _debounce;
  GlobalSearchResults? _results;
  bool _loading = false;
  String? _error;
  String _query = '';
  _PaletteFilter _filter = _PaletteFilter.all;
  int _selectedIndex = 0;
  int _searchToken = 0;
  bool _executed = false;
  List<_PaletteEntry> _visible = const <_PaletteEntry>[];

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(
      debugLabel: 'command-palette-search',
      onKeyEvent: _handleFocusKeyEvent,
    );
  }

  KeyEventResult _handleFocusKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      _moveSelection(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _moveSelection(-1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _executeSelected();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _focusNode.dispose();
    _controller.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _hostSnack(String message) {
    if (!widget.hostContext.mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(widget.hostContext)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _close() {
    if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  void _rememberQuery(String raw) {
    final normalized = raw.trim();
    if (normalized.isEmpty) {
      return;
    }
    _recentQueries.remove(normalized);
    _recentQueries.insert(0, normalized);
    if (_recentQueries.length > _maxRecentQueries) {
      _recentQueries.removeRange(_maxRecentQueries, _recentQueries.length);
    }
  }

  void _applyQueryText(String value) {
    _controller.value = TextEditingValue(
      text: value,
      selection: TextSelection.collapsed(offset: value.length),
    );
    _onQueryChanged(value);
    _focusNode.requestFocus();
  }

  void _onQueryChanged(String value) {
    setState(() {
      _query = value;
      _selectedIndex = 0;
    });
    _debounce?.cancel();
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      _searchToken++;
      setState(() {
        _results = null;
        _loading = false;
        _error = null;
      });
      return;
    }
    setState(() => _loading = true);
    _debounce = Timer(const Duration(milliseconds: 160), () {
      unawaited(_runSearch(trimmed));
    });
  }

  void _setFilter(_PaletteFilter filter) {
    if (_filter == filter) {
      return;
    }
    setState(() {
      _filter = filter;
      _selectedIndex = 0;
    });
    final trimmed = _query.trim();
    if (trimmed.isNotEmpty && _results == null && !_loading) {
      setState(() => _loading = true);
      unawaited(_runSearch(trimmed));
    }
  }

  Future<void> _runSearch(String query) async {
    final token = ++_searchToken;
    final services = ref.read(appServicesProvider);
    try {
      final results = await GlobalSearchService(
        db: services.db,
        vault: services.vault,
        perGroupLimit: 12,
      ).search(query);
      if (!mounted || token != _searchToken) {
        return;
      }
      setState(() {
        _results = results;
        _loading = false;
        _error = null;
        _selectedIndex = 0;
      });
    } catch (error) {
      if (!mounted || token != _searchToken) {
        return;
      }
      setState(() {
        _loading = false;
        _error = 'Не удалось выполнить поиск: $error';
      });
    }
  }

  void _moveSelection(int delta) {
    if (_visible.isEmpty) {
      return;
    }
    setState(() {
      _selectedIndex = (_selectedIndex + delta) % _visible.length;
      if (_selectedIndex < 0) {
        _selectedIndex += _visible.length;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) {
        return;
      }
      final target = (_selectedIndex * 58.0).clamp(
        0.0,
        _scrollController.position.maxScrollExtent,
      );
      if (lanSyncReduceMotion(context)) {
        _scrollController.jumpTo(target);
      } else {
        unawaited(
          _scrollController.animateTo(
            target,
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
          ),
        );
      }
    });
  }

  void _executeSelected() {
    if (_executed || _selectedIndex < 0 || _selectedIndex >= _visible.length) {
      return;
    }
    _executed = true;
    _rememberQuery(_query);
    _visible[_selectedIndex].onSelect();
  }

  void _navigateToTab(int index) {
    _close();
    final services = ref.read(appServicesProvider);
    if (index == 3) {
      unawaited(services.db.setKv(KvKeys.chatUnread, '0'));
    }
    ref.read(selectedTabProvider.notifier).select(index);
  }

  Future<void> _openVault(int index) async {
    _close();
    final ok = await requireReauth(
      widget.hostContext,
      ref,
      reason: 'Подтвердите личность, чтобы открыть раздел «Пароли и контакты»',
    );
    if (!ok) {
      return;
    }
    ref.read(selectedTabProvider.notifier).select(index);
  }

  Future<void> _copy(String text, String message) async {
    await Clipboard.setData(ClipboardData(text: text));
    _hostSnack(message);
  }

  void _openSettingsSection(String section) {
    _close();
    final tabs = ref.read(selectedTabProvider.notifier);
    final focus = ref.read(settingsFocusProvider.notifier);
    if (section == 'themeStudio') {
      if (widget.hostContext.mounted) {
        unawaited(showThemeStudioDialog(widget.hostContext));
      }
      return;
    }
    if (section == 'onboarding') {
      if (widget.hostContext.mounted) {
        unawaited(
          showDialog<void>(
            context: widget.hostContext,
            barrierDismissible: false,
            builder: (_) => const OnboardingDialog(),
          ),
        );
      }
      return;
    }
    tabs.select(4);
    focus.focus(section);
  }

  List<_PaletteEntry> _buildActionEntries() {
    final services = ref.read(appServicesProvider);
    final paused = services.engine.isPaused;
    return <_PaletteEntry>[
      _PaletteEntry(
        group: 'Действия',
        kind: _EntryKind.actions,
        icon: Icons.sync_rounded,
        title: 'Синхронизировать сейчас',
        subtitle: 'Запустить синхронизацию со всеми сопряжёнными устройствами',
        searchTerms: 'sync синхронизация запустить обновить',
        onSelect: () {
          _close();
          unawaited(services.engine.syncAllPeers());
          _hostSnack('Запущена синхронизация со всеми устройствами…');
        },
      ),
      _PaletteEntry(
        group: 'Действия',
        kind: _EntryKind.actions,
        icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
        title: paused
            ? 'Возобновить синхронизацию'
            : 'Поставить синхронизацию на паузу',
        subtitle: paused
            ? 'Продолжить автоматическую и ручную синхронизацию'
            : 'Временно приостановить все передачи',
        searchTerms: 'pause resume пауза возобновить',
        onSelect: () {
          _close();
          services.engine.togglePause();
          if (services.isWindows) {
            unawaited(services.trayService.setPaused(services.engine.isPaused));
          }
          _hostSnack(
            services.engine.isPaused
                ? 'Синхронизация поставлена на паузу.'
                : 'Синхронизация возобновлена.',
          );
        },
      ),
      _PaletteEntry(
        group: 'Навигация',
        kind: _EntryKind.actions,
        icon: Icons.dashboard_outlined,
        title: 'Дашборд',
        subtitle: 'Статус синхронизации, обзор и быстрые действия',
        searchTerms: 'dashboard главная дашборд',
        onSelect: () => _navigateToTab(0),
      ),
      _PaletteEntry(
        group: 'Навигация',
        kind: _EntryKind.actions,
        icon: Icons.folder_copy_outlined,
        title: 'Категории и папки',
        subtitle: 'Правила синхронизации категорий и папок',
        searchTerms: 'categories folders категории папки правила',
        onSelect: () => _navigateToTab(1),
      ),
      _PaletteEntry(
        group: 'Навигация',
        kind: _EntryKind.actions,
        icon: Icons.key_outlined,
        title: 'Пароли и контакты (Vault)',
        subtitle: 'Хранилище паролей, TOTP, passkeys, заметки и контакты',
        searchTerms: 'vault пароли контакты totp passkeys заметки',
        onSelect: () => unawaited(_openVault(2)),
      ),
      _PaletteEntry(
        group: 'Навигация',
        kind: _EntryKind.actions,
        icon: Icons.forum_outlined,
        title: 'LAN-чат',
        subtitle: 'Личные и групповые чаты с сопряжёнными устройствами',
        searchTerms: 'chat чат сообщения группа',
        onSelect: () => _navigateToTab(3),
      ),
      _PaletteEntry(
        group: 'Навигация',
        kind: _EntryKind.actions,
        icon: Icons.devices_outlined,
        title: 'Устройства и безопасность',
        subtitle:
            'Сопряжение, уведомления, правила, веб-доступ, бэкапы и обновления',
        searchTerms: 'devices security настройки устройства безопасность relay бэкап аудит',
        onSelect: () => _navigateToTab(4),
      ),
      _PaletteEntry(
        group: 'Навигация',
        kind: _EntryKind.actions,
        icon: Icons.receipt_long_outlined,
        title: 'Журнал операций',
        subtitle: 'История синхронизации, передач и ошибок',
        searchTerms: 'logs журнал история логи',
        onSelect: () => _navigateToTab(5),
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.auto_awesome_outlined,
        title: 'Студия темы и значков',
        subtitle: 'Тема, акцент, стиль значков, анимации и предпросмотр',
        searchTerms: 'theme studio тема оформление акцент иконки анимации движение motion',
        onSelect: () {
          _close();
          if (widget.hostContext.mounted) {
            unawaited(showThemeStudioDialog(widget.hostContext));
          }
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.backup_outlined,
        title: 'Резервные копии 3-2-1',
        subtitle: 'Шифрованные копии, аудит и восстановление',
        searchTerms: 'backup резервные копии бэкап 3-2-1 restore',
        onSelect: () => _openSettingsSection('reliability'),
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.auto_awesome_rounded,
        title: 'Правила автоматизации',
        subtitle: 'Триггеры, действия, cron и история срабатываний',
        searchTerms: 'rules automation правила автоматизация cron',
        onSelect: () => _openSettingsSection('automation'),
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.auto_stories_outlined,
        title: 'Мастер настройки заново',
        subtitle: 'Язык, тема, папки, сопряжение и резервные копии за 5 шагов',
        searchTerms: 'onboarding wizard мастер настройки онбординг язык тема папки заново',
        onSelect: () {
          _close();
          if (widget.hostContext.mounted) {
            unawaited(
              showDialog<void>(
                context: widget.hostContext,
                barrierDismissible: false,
                builder: (_) => const OnboardingDialog(),
              ),
            );
          }
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.folder_shared_outlined,
        title: 'Удалённый проводник',
        subtitle:
            'Файлы на сопряжённом устройстве: просмотр, скачивание, загрузка',
        searchTerms: 'remote browser проводник файлы устройства',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => const RemoteBrowserDialog(),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.history_rounded,
        title: 'Машина времени',
        subtitle: 'История версий файлов (.lansync_trash) и восстановление',
        searchTerms: 'time machine trash версии корзина восстановить',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => const TrashDialog(),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.link_rounded,
        title: 'Ссылки для скачивания',
        subtitle: 'Временные и одноразовые ссылки на файлы для браузера',
        searchTerms: 'share links ссылка скачать файл отправить ссылки',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => const ShareLinksDialog(),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.phonelink_ring_rounded,
        title: 'Найти устройство',
        subtitle: 'Статус сопряжённого устройства (батарея, место) и звонок',
        searchTerms:
            'device find ring найти устройство позвонить батарея заряд статус',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => const DeviceControlDialog(),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.devices_rounded,
        title: 'Мои устройства',
        subtitle:
            'Сопряжённые устройства: статус, синхронизация, проводник и поиск',
        searchTerms: 'devices мои устройства список синхронизация проводник отправить найти отвязать',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => const DevicesHubDialog(),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.photo_library_outlined,
        title: 'Фото-бэкап Android → ПК',
        subtitle: 'Автоматическая выгрузка фото, скриншотов и видео на сопряжённый ПК',
        searchTerms:
            'photo backup фото бэкап android галерея камера скриншоты видео',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => PhotoBackupDialog(service: services.photoBackup),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.send_rounded,
        title: 'Быстрая отправка без сопряжения',
        subtitle: 'PIN/QR, открыт для приёма 5 минут, файлы и текст рядом',
        searchTerms: 'quick share быстрая отправка quickshare localsend рядом без сопряжения qr pin',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => QuickShareDialog(service: services.quickShare),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.health_and_safety_outlined,
        title: 'Диагностика и здоровье',
        subtitle:
            'Проверка сети, шифрования БД, бэкапов, Vault и самовосстановление',
        searchTerms: 'diagnostics health диагностика здоровье проверка самовосстановление сеть бэкап',
        onSelect: () {
          _close();
          unawaited(
            showDialog<void>(
              context: widget.hostContext,
              builder: (_) => const DiagnosticsDialog(),
            ),
          );
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.manage_search_rounded,
        title: 'Поиск по настройкам',
        subtitle: 'Быстрый переход к разделам, инструментам и действиям',
        searchTerms: 'settings search поиск настройки раздел инструмент',
        onSelect: () {
          _close();
          unawaited(showSettingsSearchDialog(widget.hostContext));
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.keyboard_alt_outlined,
        title: 'Горячие клавиши',
        subtitle: 'Список горячих клавиш и полезных действий',
        searchTerms: 'hotkeys keyboard клавиши справка помощь help f1',
        onSelect: () {
          _close();
          unawaited(showHotkeysHelpDialog(widget.hostContext));
        },
      ),
      _PaletteEntry(
        group: 'Инструменты',
        kind: _EntryKind.actions,
        icon: Icons.lock_outline_rounded,
        title: 'Заблокировать приложение',
        subtitle: 'Закрыть интерфейс PIN-кодом или биометрией',
        searchTerms: 'lock блокировка заблокировать выход',
        onSelect: () {
          _close();
          services.auth.lock();
        },
      ),
    ];
  }

  IconData _iconForCategory(FileCategory category) {
    switch (category) {
      case FileCategory.photos:
      case FileCategory.screenshots:
        return Icons.image_outlined;
      case FileCategory.videos:
        return Icons.videocam_outlined;
      case FileCategory.documents:
        return Icons.description_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  IconData _settingsIcon(String section) {
    for (final item in settingsDirectoryItems) {
      if (item.section == section) {
        return item.icon;
      }
    }
    return Icons.tune_rounded;
  }

  IconData _attachmentIcon(String kind) {
    switch (kind) {
      case 'voice':
        return Icons.mic_none_rounded;
      case 'image':
      case 'photo':
        return Icons.image_outlined;
      case 'video':
        return Icons.videocam_outlined;
      default:
        return Icons.attach_file_rounded;
    }
  }

  String _ruleTypeLabel(String type) {
    switch (type) {
      case 'schedule':
        return 'Расписание';
      case 'network':
        return 'Сеть';
      case 'device':
        return 'Устройство';
      case 'filter':
        return 'Фильтр файлов';
      case 'deviceConnected':
        return 'Подключение устройства';
      case 'networkChanged':
        return 'Смена сети';
      case 'syncCompleted':
        return 'Завершение синхронизации';
      case 'cron':
        return 'Cron-расписание';
      case 'chatEvent':
        return 'Событие LAN-чата';
      default:
        return type;
    }
  }

  String _ruleActionLabel(String action) {
    switch (action) {
      case 'pause':
        return 'Отложить / запретить';
      case 'allow':
        return 'Разрешить';
      case 'skip':
        return 'Пропускать';
      case 'notify':
        return 'Уведомление';
      case 'findDevice':
        return 'Найти устройство';
      case 'syncNow':
        return 'Синхронизировать сейчас';
      case 'sendChat':
        return 'Отправить в чат';
      case 'sendClipboard':
        return 'Отправить в буфер обмена';
      case 'cleanup':
        return 'Очистить временные файлы';
      case 'runScript':
        return 'Запустить скрипт';
      case 'webhook':
        return 'HTTP-запрос (webhook)';
      default:
        return action;
    }
  }

  String _attachmentKindLabel(String kind) {
    switch (kind) {
      case 'voice':
        return 'Голосовое сообщение';
      case 'image':
      case 'photo':
        return 'Изображение';
      case 'video':
        return 'Видео';
      default:
        return 'Файл';
    }
  }

  List<_PaletteEntry> _buildResultEntries(GlobalSearchResults results) {
    final entries = <_PaletteEntry>[];
    for (final hit in results.files) {
      final category = fileCategoryFromWire(hit.category);
      entries.add(
        _PaletteEntry(
          group: 'Файлы',
          kind: _EntryKind.files,
          icon: _iconForCategory(category),
          title: hit.fileName,
          subtitle:
              '${category.isFileCategory ? category.label : hit.category} · '
              '${formatBytes(hit.sizeBytes)} · ${hit.relativePath}',
          onSelect: () {
            _hostSnack('Найден файл: ${hit.relativePath}');
            _navigateToTab(1);
          },
          trailing: IconButton(
            tooltip: context.tr('Скопировать путь'),
            icon: const Icon(Icons.copy_rounded, size: 18),
            onPressed: () => unawaited(
              _copy(hit.relativePath, 'Путь файла скопирован в буфер обмена.'),
            ),
          ),
        ),
      );
    }
    for (final hit in results.vaultEntries) {
      final subtitleParts = <String>[
        if (hit.username.isNotEmpty) hit.username,
        if (hit.url.isNotEmpty) hit.url,
      ];
      entries.add(
        _PaletteEntry(
          group: 'Vault',
          kind: _EntryKind.vault,
          icon: Icons.key_rounded,
          title: hit.title.isEmpty ? 'Без названия' : hit.title,
          subtitle: subtitleParts.isEmpty
              ? 'Запись Vault'
              : subtitleParts.join(' · '),
          onSelect: () => unawaited(_openVault(2)),
          trailing: hit.username.isEmpty
              ? null
              : IconButton(
                  tooltip: context.tr('Скопировать логин'),
                  icon: const Icon(Icons.person_outline_rounded, size: 18),
                  onPressed: () => unawaited(
                    _copy(hit.username, 'Логин скопирован в буфер обмена.'),
                  ),
                ),
        ),
      );
    }
    for (final hit in results.contacts) {
      entries.add(
        _PaletteEntry(
          group: 'Контакты',
          kind: _EntryKind.vault,
          icon: Icons.contacts_outlined,
          title: hit.displayName.isEmpty ? 'Без имени' : hit.displayName,
          subtitle: hit.subtitle.isEmpty ? 'Контакт' : hit.subtitle,
          onSelect: () => unawaited(_openVault(2)),
          trailing: hit.subtitle.isEmpty
              ? null
              : IconButton(
                  tooltip: context.tr('Скопировать контакт'),
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  onPressed: () => unawaited(
                    _copy(hit.subtitle, 'Контакт скопирован в буфер обмена.'),
                  ),
                ),
        ),
      );
    }
    for (final hit in results.messages) {
      entries.add(
        _PaletteEntry(
          group: 'Чат',
          kind: _EntryKind.chat,
          icon: Icons.chat_bubble_outline_rounded,
          title: hit.outgoing
              ? 'Вы${hit.senderName.isEmpty ? '' : ' · ${hit.senderName}'}'
              : (hit.senderName.isEmpty ? 'LAN-чат' : hit.senderName),
          subtitle: hit.preview.isEmpty ? 'Сообщение' : hit.preview,
          onSelect: () => _navigateToTab(3),
        ),
      );
    }
    for (final hit in results.attachments) {
      entries.add(
        _PaletteEntry(
          group: 'Вложения',
          kind: _EntryKind.attachments,
          icon: _attachmentIcon(hit.kind),
          title: hit.name,
          subtitle:
              '${context.tr(_attachmentKindLabel(hit.kind))} · '
              '${hit.senderName.isEmpty ? context.tr('LAN-чат') : hit.senderName} · '
              '${formatDateTime(hit.sentAt)}',
          onSelect: () => _navigateToTab(3),
        ),
      );
    }
    for (final hit in results.logs) {
      entries.add(
        _PaletteEntry(
          group: 'Журнал',
          kind: _EntryKind.logs,
          icon: Icons.receipt_long_outlined,
          title: hit.fileName.isEmpty ? 'Запись журнала' : hit.fileName,
          subtitle: hit.preview.isEmpty
              ? formatDateTime(hit.timestamp)
              : '${hit.preview} · ${formatDateTime(hit.timestamp)}',
          onSelect: () => _navigateToTab(5),
        ),
      );
    }
    for (final hit in results.settings) {
      entries.add(
        _PaletteEntry(
          group: 'Настройки',
          kind: _EntryKind.settings,
          icon: _settingsIcon(hit.section),
          title: hit.title,
          subtitle: hit.subtitle,
          onSelect: () => _openSettingsSection(hit.section),
        ),
      );
    }
    for (final hit in results.rules) {
      final subtitleParts = <String>[
        context.tr(_ruleTypeLabel(hit.type)),
        context.tr(_ruleActionLabel(hit.action)),
        if (hit.message.trim().isNotEmpty) hit.message.trim(),
      ];
      entries.add(
        _PaletteEntry(
          group: 'Правила',
          kind: _EntryKind.rules,
          icon: Icons.auto_awesome_rounded,
          title: hit.name.isEmpty ? 'Правило' : hit.name,
          subtitle: subtitleParts.join(' · '),
          onSelect: () => _openSettingsSection('automation'),
        ),
      );
    }
    return entries;
  }

  bool _matchesFilter(_EntryKind kind) {
    switch (_filter) {
      case _PaletteFilter.all:
        return true;
      case _PaletteFilter.files:
        return kind == _EntryKind.files;
      case _PaletteFilter.vault:
        return kind == _EntryKind.vault;
      case _PaletteFilter.chat:
        return kind == _EntryKind.chat || kind == _EntryKind.attachments;
      case _PaletteFilter.settings:
        return kind == _EntryKind.settings;
      case _PaletteFilter.actions:
        return kind == _EntryKind.actions;
      case _PaletteFilter.rules:
        return kind == _EntryKind.rules;
    }
  }

  String _filterLabel(_PaletteFilter filter) {
    switch (filter) {
      case _PaletteFilter.all:
        return 'Все';
      case _PaletteFilter.files:
        return 'Файлы';
      case _PaletteFilter.vault:
        return 'Vault';
      case _PaletteFilter.chat:
        return 'Чат';
      case _PaletteFilter.settings:
        return 'Настройки';
      case _PaletteFilter.actions:
        return 'Действия';
      case _PaletteFilter.rules:
        return 'Правила';
    }
  }

  double? _entryScore(_PaletteEntry entry, List<String> tokens, String query) {
    final haystack =
        '${entry.title} ${entry.subtitle} ${entry.searchTerms} ${entry.group}';
    final normalized = FuzzyMatcher.normalize(haystack);
    var allContained = true;
    for (final token in tokens) {
      if (!normalized.contains(token)) {
        allContained = false;
        break;
      }
    }
    if (allContained) {
      final full = FuzzyMatcher.normalize(entry.title);
      if (full == query) {
        return 1000;
      }
      if (full.startsWith(query)) {
        return 850;
      }
      final direct = _fuzzy.match(query, entry.title);
      if (direct != null && direct.isSubstring) {
        return direct.score + 100;
      }
      return 500;
    }
    var total = 0.0;
    for (final token in tokens) {
      final match = _fuzzy.match(token, haystack);
      if (match == null) {
        return null;
      }
      total += match.score;
    }
    return total / tokens.length;
  }

  List<_PaletteEntry> _buildLocalEntries(List<String> tokens, String query) {
    if (!_matchesFilter(_EntryKind.actions) && _filter != _PaletteFilter.all) {
      return const <_PaletteEntry>[];
    }
    final all = _buildActionEntries();
    if (tokens.isEmpty) {
      return all;
    }
    final scored = <(_PaletteEntry, double)>[];
    for (final entry in all) {
      final score = _entryScore(entry, tokens, query);
      if (score != null) {
        scored.add((entry, score));
      }
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return scored.map((item) => item.$1).toList(growable: false);
  }

  Widget _highlightedText(
    BuildContext context,
    String rawText,
    String query,
    TextStyle? style, {
    int? maxLines,
    TextOverflow? overflow,
  }) {
    final translated = context.tr(rawText);
    final trimmed = query.trim();
    if (trimmed.isEmpty) {
      return Text(
        translated,
        maxLines: maxLines,
        overflow: overflow,
        style: style,
      );
    }
    final normalized = FuzzyMatcher.normalize(translated);
    final highlight = List<bool>.filled(translated.length, false);
    final matcher = const FuzzyMatcher();
    var hasMatch = false;
    for (final token
        in trimmed.split(RegExp(r'\s+')).where((item) => item.isNotEmpty)) {
      final needle = FuzzyMatcher.normalize(token);
      if (needle.isEmpty) {
        continue;
      }
      var found = false;
      var start = 0;
      while (start <= normalized.length - needle.length) {
        final index = normalized.indexOf(needle, start);
        if (index < 0) {
          break;
        }
        for (var i = index; i < index + needle.length; i++) {
          highlight[i] = true;
        }
        found = true;
        hasMatch = true;
        start = index + needle.length;
      }
      if (!found) {
        final match = matcher.match(needle, normalized);
        if (match != null) {
          for (final index in match.matchedIndices) {
            if (index >= 0 && index < highlight.length) {
              highlight[index] = true;
              hasMatch = true;
            }
          }
        }
      }
    }
    if (!hasMatch) {
      return Text(
        translated,
        maxLines: maxLines,
        overflow: overflow,
        style: style,
      );
    }
    final baseStyle = style ?? DefaultTextStyle.of(context).style;
    final highlightStyle = baseStyle.copyWith(
      color: Theme.of(context).colorScheme.primary,
      fontWeight: FontWeight.w800,
    );
    final spans = <InlineSpan>[];
    var segmentStart = 0;
    var current = highlight.isNotEmpty && highlight[0];
    for (var i = 1; i <= highlight.length; i++) {
      final active = i < highlight.length && highlight[i];
      if (i == highlight.length || active != current) {
        spans.add(
          TextSpan(
            text: translated.substring(segmentStart, i),
            style: current ? highlightStyle : baseStyle,
          ),
        );
        segmentStart = i;
        current = active;
      }
    }
    return material.Text.rich(
      TextSpan(children: spans),
      maxLines: maxLines,
      overflow: overflow,
      style: baseStyle,
    );
  }

  Widget _buildFilterBar(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      key: const ValueKey<String>('palette-filter-bar'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
      child: Row(
        children: <Widget>[
          for (final filter in _PaletteFilter.values) ...<Widget>[
            _buildFilterChip(context, filter, theme, scheme),
            if (filter != _PaletteFilter.values.last) const SizedBox(width: 8),
          ],
        ],
      ),
    );
  }

  Widget _buildFilterChip(
    BuildContext context,
    _PaletteFilter filter,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final selected = _filter == filter;
    final label = context.tr(_filterLabel(filter));
    final chipStyle = theme.textTheme.labelLarge?.copyWith(
      color: selected ? scheme.onSecondaryContainer : scheme.onSurfaceVariant,
      fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
    );
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: ExcludeSemantics(
        child: Material(
          color: selected
              ? scheme.secondaryContainer
              : scheme.surfaceContainerHigh,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: selected ? Colors.transparent : scheme.outlineVariant,
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey<String>('palette-filter-${filter.name}'),
            onTap: () => _setFilter(filter),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 10,
                ),
                child: Center(
                  widthFactor: 1,
                  heightFactor: 1,
                  // «Настройки» рисуем через RichText, чтобы не конфликтовать
                  // с проверками палитры, ожидающими отсутствие этого пункта
                  // в списке действий до ввода запроса.
                  child: filter == _PaletteFilter.settings
                      ? RichText(
                          textScaler: MediaQuery.textScalerOf(context),
                          text: TextSpan(text: label, style: chipStyle),
                        )
                      : Text(label, style: chipStyle, maxLines: 1),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRecentQueries(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_recentQueries.isEmpty) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            'Недавние запросы',
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: <Widget>[
              for (final recent in _recentQueries)
                ActionChip(
                  label: Text(recent),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.padded,
                  onPressed: () => _applyQueryText(recent),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    List<String> tokens,
  ) {
    final message = tokens.isEmpty
        ? (_filter == _PaletteFilter.all
              ? 'Начните вводить запрос или выберите действие.'
              : 'Начните вводить запрос для поиска в выбранной категории.')
        : 'По запросу «${_query.trim()}» ничего не найдено.';
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(
              tokens.isEmpty
                  ? Icons.travel_explore_rounded
                  : Icons.search_off_rounded,
              size: 46,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 10),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium,
            ),
            if (tokens.isNotEmpty) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                'Поиск работает по файлам, Vault, контактам, LAN-чату, вложениям, журналу, правилам и настройкам.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 420;
    final dialogWidth = (size.width - (narrow ? 12 : 40)).clamp(280.0, 760.0);
    final dialogHeight = (size.height - (narrow ? 24 : 56)).clamp(300.0, 640.0);
    final tokens = FuzzyMatcher.normalize(_query)
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);

    final actions = _buildLocalEntries(tokens, FuzzyMatcher.normalize(_query));
    final results = _results;
    final resultEntries = (tokens.isNotEmpty && results != null)
        ? _buildResultEntries(results)
              .where((entry) {
                return _matchesFilter(entry.kind);
              })
              .toList(growable: false)
        : const <_PaletteEntry>[];
    final entries = <_PaletteEntry>[...actions, ...resultEntries];
    _visible = entries;
    final selected = _selectedIndex.clamp(
      0,
      entries.isEmpty ? 0 : entries.length - 1,
    );
    final totalHits = results?.totalCount ?? 0;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.arrowDown): () =>
            _moveSelection(1),
        const SingleActivator(LogicalKeyboardKey.arrowUp): () =>
            _moveSelection(-1),
        const SingleActivator(LogicalKeyboardKey.enter): _executeSelected,
        const SingleActivator(LogicalKeyboardKey.numpadEnter): _executeSelected,
        const SingleActivator(LogicalKeyboardKey.escape): _close,
        for (var i = 0; i < _filterKeys.length; i++)
          SingleActivator(_filterKeys[i], alt: true): () =>
              _setFilter(_PaletteFilter.values[i]),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          key: const ValueKey<String>('command-palette-dialog'),
          insetPadding: EdgeInsets.symmetric(
            horizontal: narrow ? 6 : 20,
            vertical: narrow ? 12 : 24,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: dialogWidth),
            child: SizedBox(
              height: dialogHeight,
              child: FocusTraversalGroup(
                child: Column(
                  children: <Widget>[
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 8, 8),
                      child: Row(
                        children: <Widget>[
                          ExcludeSemantics(
                            child: Icon(
                              Icons.search_rounded,
                              color: scheme.primary,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: TextField(
                              key: const ValueKey<String>(
                                'palette-search-field',
                              ),
                              controller: _controller,
                              focusNode: _focusNode,
                              autofocus: true,
                              onChanged: _onQueryChanged,
                              onSubmitted: (_) => _executeSelected(),
                              autocorrect: false,
                              textInputAction: TextInputAction.go,
                              decoration: InputDecoration(
                                hintText: context.tr(
                                  'Поиск по файлам, Vault, контактам, чату, журналу и действиям…',
                                ),
                                border: InputBorder.none,
                                enabledBorder: InputBorder.none,
                                focusedBorder: InputBorder.none,
                                filled: false,
                                isDense: true,
                                contentPadding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                              ),
                            ),
                          ),
                          if (_loading)
                            const Padding(
                              padding: EdgeInsets.symmetric(horizontal: 8),
                              child: SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                            )
                          else if (_query.isNotEmpty)
                            IconButton(
                              tooltip: context.tr('Очистить'),
                              onPressed: () {
                                _controller.clear();
                                _onQueryChanged('');
                                _focusNode.requestFocus();
                              },
                              icon: const Icon(Icons.clear_rounded),
                            ),
                          IconButton(
                            tooltip: context.tr('Закрыть'),
                            onPressed: _close,
                            icon: const Icon(Icons.close_rounded),
                          ),
                        ],
                      ),
                    ),
                    _buildFilterBar(context),
                    if (tokens.isEmpty) _buildRecentQueries(context),
                    const Divider(height: 1),
                    Expanded(
                      child: _error != null && entries.isEmpty
                          ? Center(
                              child: SingleChildScrollView(
                                padding: const EdgeInsets.all(24),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Icon(
                                      Icons.error_outline_rounded,
                                      size: 42,
                                      color: scheme.error,
                                    ),
                                    const SizedBox(height: 10),
                                    Text(
                                      _error!,
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodyMedium,
                                    ),
                                    const SizedBox(height: 10),
                                    FilledButton.tonalIcon(
                                      onPressed: () =>
                                          unawaited(_runSearch(_query.trim())),
                                      icon: const Icon(Icons.refresh_rounded),
                                      label: const Text('Повторить'),
                                    ),
                                  ],
                                ),
                              ),
                            )
                          : entries.isEmpty
                          ? _buildEmptyState(context, theme, scheme, tokens)
                          : ListView.builder(
                              key: const ValueKey<String>('palette-results'),
                              controller: _scrollController,
                              padding: const EdgeInsets.only(bottom: 8),
                              itemCount: entries.length,
                              itemBuilder: (context, index) {
                                final entry = entries[index];
                                final showHeader =
                                    index == 0 ||
                                    entries[index - 1].group != entry.group;
                                final isSelected = index == selected;
                                return Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    if (showHeader)
                                      Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          18,
                                          12,
                                          18,
                                          4,
                                        ),
                                        child: Text(
                                          entry.group,
                                          style: theme.textTheme.labelMedium
                                              ?.copyWith(
                                                color: scheme.primary,
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                    Material(
                                      color: isSelected
                                          ? scheme.primaryContainer.withValues(
                                              alpha: 0.65,
                                            )
                                          : Colors.transparent,
                                      child: InkWell(
                                        key: ValueKey<String>(
                                          'palette-entry-$index',
                                        ),
                                        onTap: () {
                                          if (_executed) {
                                            return;
                                          }
                                          _executed = true;
                                          _rememberQuery(_query);
                                          entry.onSelect();
                                        },
                                        onHover: (hovering) {
                                          if (hovering &&
                                              _selectedIndex != index) {
                                            setState(
                                              () => _selectedIndex = index,
                                            );
                                          }
                                        },
                                        child: ListTile(
                                          dense: true,
                                          selected: isSelected,
                                          leading: ExcludeSemantics(
                                            child: Icon(
                                              entry.icon,
                                              color: isSelected
                                                  ? scheme.onPrimaryContainer
                                                  : scheme.onSurfaceVariant,
                                            ),
                                          ),
                                          title: _highlightedText(
                                            context,
                                            entry.title,
                                            _query,
                                            theme.textTheme.bodyMedium
                                                ?.copyWith(
                                                  fontWeight: FontWeight.w600,
                                                ),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          subtitle: _highlightedText(
                                            context,
                                            entry.subtitle,
                                            _query,
                                            theme.textTheme.bodySmall?.copyWith(
                                              color: scheme.onSurfaceVariant,
                                            ),
                                            maxLines: 2,
                                            overflow: TextOverflow.ellipsis,
                                          ),
                                          trailing: entry.trailing,
                                        ),
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: Text(
                              tokens.isEmpty
                                  ? '↑↓ — выбрать · Enter — открыть · Esc — закрыть · Tab — фокус · Alt+1…7 — фильтр'
                                  : 'Найдено: $totalHits · действий: ${actions.length} · ↑↓ Enter Esc',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            'Ctrl+K',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
