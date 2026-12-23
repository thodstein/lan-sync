/// Глобальный поиск и командная палитра (Ctrl+K): быстрые действия навигации,
/// поиск по файлам, Vault, контактам, LAN-чату и журналу.
library;

import 'dart:async';

import 'package:flutter/services.dart'
    show Clipboard, ClipboardData, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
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
import '../widgets/hotkeys_help_dialog.dart';
import '../widgets/reauth_dialog.dart';

/// Открывает командную палитру (глобальный поиск и действия).
Future<void> showCommandPalette(BuildContext context, WidgetRef ref) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => CommandPaletteDialog(hostContext: context),
  );
}

class _PaletteEntry {
  const _PaletteEntry({
    required this.group,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.onSelect,
    this.searchTerms = '',
    this.trailing,
  });

  final String group;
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
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  Timer? _debounce;
  GlobalSearchResults? _results;
  bool _loading = false;
  String? _error;
  String _query = '';
  int _selectedIndex = 0;
  int _searchToken = 0;
  List<_PaletteEntry> _visible = const <_PaletteEntry>[];

  @override
  void dispose() {
    _debounce?.cancel();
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

  Future<void> _runSearch(String query) async {
    final token = ++_searchToken;
    final services = ref.read(appServicesProvider);
    try {
      final results = await GlobalSearchService(
        db: services.db,
        vault: services.vault,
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
      unawaited(
        _scrollController.animateTo(
          target,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOut,
        ),
      );
    });
  }

  void _executeSelected() {
    if (_selectedIndex < 0 || _selectedIndex >= _visible.length) {
      return;
    }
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

  List<_PaletteEntry> _buildActionEntries() {
    final services = ref.read(appServicesProvider);
    final paused = services.engine.isPaused;
    return <_PaletteEntry>[
      _PaletteEntry(
        group: 'Действия',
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
        icon: Icons.dashboard_outlined,
        title: 'Дашборд',
        subtitle: 'Статус синхронизации, обзор и быстрые действия',
        searchTerms: 'dashboard главная дашборд',
        onSelect: () => _navigateToTab(0),
      ),
      _PaletteEntry(
        group: 'Навигация',
        icon: Icons.folder_copy_outlined,
        title: 'Категории и папки',
        subtitle: 'Правила синхронизации категорий и папок',
        searchTerms: 'categories folders категории папки правила',
        onSelect: () => _navigateToTab(1),
      ),
      _PaletteEntry(
        group: 'Навигация',
        icon: Icons.key_outlined,
        title: 'Пароли и контакты (Vault)',
        subtitle: 'Хранилище паролей, TOTP, passkeys, заметки и контакты',
        searchTerms: 'vault пароли контакты totp passkeys заметки',
        onSelect: () => unawaited(_openVault(2)),
      ),
      _PaletteEntry(
        group: 'Навигация',
        icon: Icons.forum_outlined,
        title: 'LAN-чат',
        subtitle: 'Личные и групповые чаты с сопряжёнными устройствами',
        searchTerms: 'chat чат сообщения группа',
        onSelect: () => _navigateToTab(3),
      ),
      _PaletteEntry(
        group: 'Навигация',
        icon: Icons.devices_outlined,
        title: 'Устройства и безопасность',
        subtitle:
            'Сопряжение, уведомления, правила, веб-доступ, бэкапы и обновления',
        searchTerms: 'devices security настройки устройства безопасность relay бэкап аудит',
        onSelect: () => _navigateToTab(4),
      ),
      _PaletteEntry(
        group: 'Навигация',
        icon: Icons.receipt_long_outlined,
        title: 'Журнал операций',
        subtitle: 'История синхронизации, передач и ошибок',
        searchTerms: 'logs журнал история логи',
        onSelect: () => _navigateToTab(5),
      ),
      _PaletteEntry(
        group: 'Инструменты',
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

  bool _matches(String haystack, List<String> tokens) {
    final lower = haystack.toLowerCase();
    for (final token in tokens) {
      if (!lower.contains(token)) {
        return false;
      }
    }
    return true;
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

  List<_PaletteEntry> _buildResultEntries(GlobalSearchResults results) {
    final entries = <_PaletteEntry>[];
    for (final hit in results.files) {
      final category = fileCategoryFromWire(hit.category);
      entries.add(
        _PaletteEntry(
          group: 'Файлы',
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
          icon: Icons.chat_bubble_outline_rounded,
          title: hit.outgoing
              ? 'Вы${hit.senderName.isEmpty ? '' : ' · ${hit.senderName}'}'
              : (hit.senderName.isEmpty ? 'LAN-чат' : hit.senderName),
          subtitle: hit.preview.isEmpty ? 'Сообщение' : hit.preview,
          onSelect: () => _navigateToTab(3),
        ),
      );
    }
    for (final hit in results.logs) {
      entries.add(
        _PaletteEntry(
          group: 'Журнал',
          icon: Icons.receipt_long_outlined,
          title: hit.fileName.isEmpty ? 'Запись журнала' : hit.fileName,
          subtitle: hit.preview.isEmpty
              ? formatDateTime(hit.timestamp)
              : '${hit.preview} · ${formatDateTime(hit.timestamp)}',
          onSelect: () => _navigateToTab(5),
        ),
      );
    }
    return entries;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);

    final actions = _buildActionEntries()
        .where(
          (entry) =>
              tokens.isEmpty ||
              _matches(
                '${entry.title} ${entry.subtitle} ${entry.searchTerms}',
                tokens,
              ),
        )
        .toList(growable: false);
    final results = _results;
    final resultEntries = (tokens.isNotEmpty && results != null)
        ? _buildResultEntries(results)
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
        const SingleActivator(LogicalKeyboardKey.escape): _close,
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 28,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SizedBox(
              height: 600,
              child: Column(
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 12, 10),
                    child: Row(
                      children: <Widget>[
                        Icon(Icons.search_rounded, color: scheme.primary),
                        const SizedBox(width: 10),
                        Expanded(
                          child: TextField(
                            controller: _controller,
                            autofocus: true,
                            onChanged: _onQueryChanged,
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
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        else if (_query.isNotEmpty)
                          IconButton(
                            tooltip: context.tr('Очистить'),
                            onPressed: () {
                              _controller.clear();
                              _onQueryChanged('');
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
                  const Divider(height: 1),
                  Expanded(
                    child: _error != null && entries.isEmpty
                        ? Center(
                            child: Padding(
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
                        ? Center(
                            child: Padding(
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
                                    tokens.isEmpty
                                        ? 'Начните вводить запрос или выберите действие.'
                                        : 'По запросу «${_query.trim()}» ничего не найдено.',
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.bodyMedium,
                                  ),
                                  if (tokens.isNotEmpty) ...<Widget>[
                                    const SizedBox(height: 6),
                                    Text(
                                      'Поиск работает по проиндексированным файлам, Vault, контактам, LAN-чату и журналу.',
                                      textAlign: TextAlign.center,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: scheme.onSurfaceVariant,
                                          ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          )
                        : ListView.builder(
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
                                      onTap: entry.onSelect,
                                      onHover: (_) {
                                        if (_selectedIndex != index) {
                                          setState(
                                            () => _selectedIndex = index,
                                          );
                                        }
                                      },
                                      child: ListTile(
                                        dense: true,
                                        leading: Icon(
                                          entry.icon,
                                          color: isSelected
                                              ? scheme.onPrimaryContainer
                                              : scheme.onSurfaceVariant,
                                        ),
                                        title: Text(
                                          entry.title,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                        ),
                                        subtitle: Text(
                                          entry.subtitle,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                                color: scheme.onSurfaceVariant,
                                              ),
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
                                ? '↑↓ — выбрать · Enter — открыть · Esc — закрыть'
                                : 'Найдено: $totalHits · действий: ${actions.length} · ↑↓ Enter Esc',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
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
    );
  }
}
