/// Единый поиск по настройкам и действиям (Ctrl+/): разделы навигации,
/// инструменты и быстрые действия с фильтрацией по словам.
library;

import 'dart:async';

import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../chat/call_screen.dart';
import '../dashboard/device_control_dialog.dart';
import '../dashboard/photo_backup_dialog.dart';
import '../dashboard/quick_share_dialog.dart';
import '../dashboard/remote_browser_dialog.dart';
import '../dashboard/share_links_dialog.dart';
import '../devices/devices_hub_dialog.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../widgets/hotkeys_help_dialog.dart';
import '../widgets/reauth_dialog.dart';
import 'diagnostics_dialog.dart';
import 'trash_dialog.dart';

/// Открывает диалог поиска по настройкам и действиям.
Future<void> showSettingsSearchDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => SettingsSearchDialog(hostContext: context),
  );
}

class _SettingsSearchEntry {
  const _SettingsSearchEntry({
    required this.group,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.keywords,
    required this.onSelect,
  });

  final String group;
  final IconData icon;
  final String title;
  final String subtitle;
  final String keywords;
  final Future<void> Function() onSelect;
}

/// Описание настройки для единого каталога поиска (Ctrl+/).
///
/// [section] совпадает с идентификатором якоря на экране
/// «Устройства и безопасность», к которому прокручивается экран.
class SettingsDirectoryItem {
  const SettingsDirectoryItem({
    required this.section,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.keywords,
    this.androidOnly = false,
    this.wifiDirectOnly = false,
  });

  final String section;
  final IconData icon;
  final String title;
  final String subtitle;
  final String keywords;
  final bool androidOnly;
  final bool wifiDirectOnly;
}

/// Каталог реальных настроек приложения (не только разделов и действий).
const List<SettingsDirectoryItem>
settingsDirectoryItems = <SettingsDirectoryItem>[
  SettingsDirectoryItem(
    section: 'appearance',
    icon: Icons.palette_outlined,
    title: 'Оформление, язык и тема',
    subtitle: 'Язык интерфейса, светлая/тёмная тема и акцентный цвет',
    keywords: 'appearance language theme язык тема оформление акцент de es en ru dark light',
  ),
  SettingsDirectoryItem(
    section: 'pairing',
    icon: Icons.qr_code_2_rounded,
    title: 'Сопряжение устройств',
    subtitle: 'QR-код, 6-значный код и список сопряжённых устройств',
    keywords: 'pairing qr сопряжение код устройства paired',
  ),
  SettingsDirectoryItem(
    section: 'trustedNetworks',
    icon: Icons.wifi_lock_rounded,
    title: 'Доверенные Wi-Fi сети',
    subtitle: 'SSID/BSSID и автосинхронизация только в доверенных Wi-Fi сетях',
    keywords: 'wifi networks trusted ssid bssid доверенные сети wi-fi',
  ),
  SettingsDirectoryItem(
    section: 'securityLock',
    icon: Icons.fingerprint_rounded,
    title: 'Биометрия, PIN и автоблокировка',
    subtitle: 'Вход по биометрии, смена PIN-кода и таймаут автоблокировки',
    keywords: 'biometrics pin lock пароль блокировка биометрия pin',
  ),
  SettingsDirectoryItem(
    section: 'recoveryKey',
    icon: Icons.key_rounded,
    title: 'Recovery Key Vault',
    subtitle: 'Ключ восстановления Vault: создать, перегенерировать, восстановить доступ',
    keywords: 'recovery key vault восстановление ключ фраза 25 слов',
  ),
  SettingsDirectoryItem(
    section: 'notifications',
    icon: Icons.notifications_active_outlined,
    title: 'Зеркалирование уведомлений',
    subtitle: 'Уведомления Android на ПК, только важные и игнор-список',
    keywords: 'notifications уведомления зеркалирование android important',
  ),
  SettingsDirectoryItem(
    section: 'autofill',
    icon: Icons.password_rounded,
    title: 'Автозаполнение Android (Autofill)',
    subtitle: 'Пароли и TOTP в приложениях и браузере на Android',
    keywords: 'autofill автозаполнение пароли totp android',
    androidOnly: true,
  ),
  SettingsDirectoryItem(
    section: 'conflict',
    icon: Icons.merge_type_rounded,
    title: 'Конфликты файлов',
    subtitle: 'Политика при конфликте версий файлов',
    keywords: 'conflict конфликты файлов политика версии',
  ),
  SettingsDirectoryItem(
    section: 'quietHours',
    icon: Icons.nightlight_round,
    title: 'Тихие часы и расписание',
    subtitle: 'Тихие часы, дни синхронизации и лимит размера файла',
    keywords: 'quiet hours тихие часы расписание дни лимит',
  ),
  SettingsDirectoryItem(
    section: 'automation',
    icon: Icons.auto_awesome_rounded,
    title: 'Правила автоматизации (Rules Engine 3.0)',
    subtitle: 'Триггеры, действия, cron, скрипты и история срабатываний',
    keywords: 'rules automation правила автоматизация cron скрипты',
  ),
  SettingsDirectoryItem(
    section: 'wifiDirect',
    icon: Icons.wifi_tethering_rounded,
    title: 'Wi-Fi Direct (без роутера)',
    subtitle: 'Прямое подключение к Android-устройству без Wi-Fi роутера',
    keywords: 'wifi direct p2p wi-fi direct без роутера android',
    wifiDirectOnly: true,
  ),
  SettingsDirectoryItem(
    section: 'diagnostics',
    icon: Icons.health_and_safety_outlined,
    title: 'Диагностика, разрешения и автозапуск',
    subtitle: 'Сеть, мастер разрешений Android, автозапуск и брандмауэр',
    keywords:
        'diagnostics permissions autostart диагностика разрешения автозапуск',
  ),
  SettingsDirectoryItem(
    section: 'webAccess',
    icon: Icons.language_rounded,
    title: 'Веб-доступ, PWA и HTTPS (TLS)',
    subtitle: 'Веб-кабинет, гостевой приём файлов, QR-вход и TLS',
    keywords: 'web access pwa tls https веб-кабинет гостевой qr',
  ),
  SettingsDirectoryItem(
    section: 'relay',
    icon: Icons.public_rounded,
    title: 'Удалённый доступ через relay',
    subtitle: 'Relay-туннель NAT traversal и статус подключения',
    keywords: 'relay remote доступ туннель nat traversal',
  ),
  SettingsDirectoryItem(
    section: 'reliability',
    icon: Icons.backup_outlined,
    title: 'Резервные копии 3-2-1, аудит и самовосстановление',
    subtitle: 'Шифрованные бэкапы, аудит безопасности и восстановление',
    keywords: 'backup audit reliability резервные копии аудит самовосстановление 3-2-1',
  ),
  SettingsDirectoryItem(
    section: 'settingsBackup',
    icon: Icons.settings_backup_restore_rounded,
    title: 'Резервная копия настроек',
    subtitle: 'Экспорт и импорт переносимых настроек без секретов',
    keywords: 'settings backup export import настройки экспорт импорт',
  ),
  SettingsDirectoryItem(
    section: 'updates',
    icon: Icons.system_update_alt_rounded,
    title: 'Обновления приложения',
    subtitle: 'Канал stable/beta, автопроверка, установка и откат',
    keywords: 'updates stable beta обновления откат канал',
  ),
];

/// Диалог «Поиск по настройкам»: фильтрует разделы и действия по словам.
class SettingsSearchDialog extends ConsumerStatefulWidget {
  const SettingsSearchDialog({super.key, required this.hostContext});

  /// Контекст экрана-владельца (AppShell): используется для SnackBar и
  /// вложенных диалогов после закрытия поиска.
  final BuildContext hostContext;

  @override
  ConsumerState<SettingsSearchDialog> createState() =>
      _SettingsSearchDialogState();
}

class _SettingsSearchDialogState extends ConsumerState<SettingsSearchDialog> {
  final TextEditingController _controller = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _controller.dispose();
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

  void _clear() {
    _controller.clear();
    setState(() => _query = '');
  }

  bool _matches(_SettingsSearchEntry entry, List<String> tokens) {
    if (tokens.isEmpty) {
      return true;
    }
    final haystack = '${entry.title} ${entry.subtitle} ${entry.keywords}'
        .toLowerCase();
    for (final token in tokens) {
      if (!haystack.contains(token)) {
        return false;
      }
    }
    return true;
  }

  Future<void> _run(Future<void> Function() action) async {
    _close();
    try {
      await action();
    } catch (error) {
      _hostSnack('Не удалось выполнить действие: $error');
    }
  }

  Future<void> _navigateToTab(int index) async {
    final services = ref.read(appServicesProvider);
    if (index == 3) {
      // Открыт чат — сбрасываем счётчик непрочитанных сообщений.
      unawaited(services.db.setKv(KvKeys.chatUnread, '0'));
    }
    ref.read(selectedTabProvider.notifier).select(index);
  }

  Future<void> _openVault() async {
    // Notifier берём до await: после закрытия диалога ref может быть уже
    // недоступен, а сам notifier живёт вместе с провайдером.
    final tabs = ref.read(selectedTabProvider.notifier);
    final ok = await requireReauth(
      widget.hostContext,
      ref,
      reason: 'Подтвердите личность, чтобы открыть раздел «Пароли и контакты»',
    );
    if (!ok) {
      return;
    }
    tabs.select(2);
  }

  Future<void> _openDialog(WidgetBuilder builder) async {
    if (!widget.hostContext.mounted) {
      return;
    }
    await showDialog<void>(context: widget.hostContext, builder: builder);
  }

  Future<void> _openHotkeysHelp() async {
    if (!widget.hostContext.mounted) {
      return;
    }
    await showHotkeysHelpDialog(widget.hostContext);
  }

  Future<void> _openSettingsSection(String section) async {
    final tabs = ref.read(selectedTabProvider.notifier);
    final focus = ref.read(settingsFocusProvider.notifier);
    tabs.select(4);
    focus.focus(section);
  }

  Future<void> _syncNow() async {
    final engine = ref.read(appServicesProvider).engine;
    _hostSnack('Запущена синхронизация со всеми устройствами…');
    unawaited(
      engine.syncAllPeers().catchError((Object error) {
        _hostSnack('Не удалось запустить синхронизацию: $error');
      }),
    );
  }

  Future<void> _togglePause() async {
    final services = ref.read(appServicesProvider);
    services.engine.togglePause();
    if (services.isWindows) {
      unawaited(services.trayService.setPaused(services.engine.isPaused));
    }
    _hostSnack(
      services.engine.isPaused
          ? 'Синхронизация поставлена на паузу.'
          : 'Синхронизация возобновлена.',
    );
  }

  Future<void> _lockApp() async {
    ref.read(appServicesProvider).auth.lock();
  }

  List<_SettingsSearchEntry> _buildEntries() {
    final services = ref.read(appServicesProvider);
    final paused = services.engine.isPaused;
    return <_SettingsSearchEntry>[
      _SettingsSearchEntry(
        group: 'Навигация',
        icon: Icons.dashboard_outlined,
        title: 'Дашборд',
        subtitle: 'Статус синхронизации, обзор и быстрые действия',
        keywords: 'dashboard главная дашборд обзор статус',
        onSelect: () => _navigateToTab(0),
      ),
      _SettingsSearchEntry(
        group: 'Навигация',
        icon: Icons.folder_copy_outlined,
        title: 'Категории и папки',
        subtitle: 'Правила синхронизации категорий и папок',
        keywords: 'categories folders категории папки правила',
        onSelect: () => _navigateToTab(1),
      ),
      _SettingsSearchEntry(
        group: 'Навигация',
        icon: Icons.key_outlined,
        title: 'Пароли и контакты (Vault)',
        subtitle: 'Хранилище паролей, TOTP, passkeys, заметки и контакты',
        keywords: 'vault пароли контакты totp passkeys заметки хранилище',
        onSelect: _openVault,
      ),
      _SettingsSearchEntry(
        group: 'Навигация',
        icon: Icons.forum_outlined,
        title: 'LAN-чат',
        subtitle: 'Личные и групповые чаты с сопряжёнными устройствами',
        keywords: 'chat чат сообщения группа',
        onSelect: () => _navigateToTab(3),
      ),
      _SettingsSearchEntry(
        group: 'Навигация',
        icon: Icons.devices_outlined,
        title: 'Устройства и безопасность',
        subtitle:
            'Сопряжение, уведомления, правила, веб-доступ, бэкапы и обновления',
        keywords: 'devices security настройки устройства безопасность relay бэкап аудит',
        onSelect: () => _navigateToTab(4),
      ),
      _SettingsSearchEntry(
        group: 'Навигация',
        icon: Icons.receipt_long_outlined,
        title: 'Журнал',
        subtitle: 'История синхронизации, передач и ошибок',
        keywords: 'logs журнал история логи операции',
        onSelect: () => _navigateToTab(5),
      ),
      for (final item in settingsDirectoryItems)
        if ((!item.androidOnly || services.isAndroid) &&
            (!item.wifiDirectOnly || services.wifiDirect.isSupported))
          _SettingsSearchEntry(
            group: 'Настройки',
            icon: item.icon,
            title: item.title,
            subtitle: item.subtitle,
            keywords: item.keywords,
            onSelect: () => _openSettingsSection(item.section),
          ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.photo_library_outlined,
        title: 'Фото-бэкап Android → ПК',
        subtitle: 'Автоматическая выгрузка фото, скриншотов и видео на сопряжённый ПК',
        keywords: 'photo backup фото бэкап android галерея камера',
        onSelect: () => _openDialog(
          (_) => PhotoBackupDialog(service: services.photoBackup),
        ),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.send_rounded,
        title: 'Быстрая отправка без сопряжения',
        subtitle: 'PIN/QR, приём 5 минут, файлы и текст рядом без сопряжения',
        keywords: 'quick share быстрая отправка localsend qr pin рядом',
        onSelect: () =>
            _openDialog((_) => QuickShareDialog(service: services.quickShare)),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.call_end_rounded,
        title: 'Журнал звонков',
        subtitle: 'Последние голосовые звонки LAN-чата',
        keywords: 'calls history звонки журнал вызовы',
        onSelect: () =>
            _openDialog((_) => CallHistoryDialog(service: services.voiceCall)),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.folder_shared_outlined,
        title: 'Удалённый проводник',
        subtitle:
            'Файлы на сопряжённом устройстве: просмотр, скачивание, загрузка',
        keywords: 'remote browser проводник файлы устройства скачать загрузить',
        onSelect: () => _openDialog((_) => const RemoteBrowserDialog()),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.history_rounded,
        title: 'Машина времени',
        subtitle: 'История версий файлов (.lansync_trash) и восстановление',
        keywords:
            'time machine trash версии корзина восстановить восстановление',
        onSelect: () => _openDialog((_) => const TrashDialog()),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.link_rounded,
        title: 'Ссылки для скачивания',
        subtitle: 'Временные и одноразовые ссылки на файлы для браузера',
        keywords: 'share links ссылка скачать файл отправить ссылки',
        onSelect: () => _openDialog((_) => const ShareLinksDialog()),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.phonelink_ring_rounded,
        title: 'Найти устройство',
        subtitle: 'Статус сопряжённого устройства (батарея, место) и звонок',
        keywords:
            'device find ring найти устройство позвонить батарея заряд статус',
        onSelect: () => _openDialog((_) => const DeviceControlDialog()),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.devices_rounded,
        title: 'Мои устройства',
        subtitle: 'Список устройств, статус синхронизации и поиск устройства',
        keywords:
            'devices hub мои устройства список синхронизация найти устройство',
        onSelect: () => _openDialog((_) => const DevicesHubDialog()),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.monitor_heart_outlined,
        title: 'Диагностика и здоровье',
        subtitle: 'Самопроверка сети, журналы диагностики и восстановление',
        keywords: 'diagnostics health диагностика здоровье самопроверка сеть проверка',
        onSelect: () => _openDialog((_) => const DiagnosticsDialog()),
      ),
      _SettingsSearchEntry(
        group: 'Инструменты',
        icon: Icons.keyboard_alt_outlined,
        title: 'Горячие клавиши',
        subtitle: 'Справка по сочетаниям клавиш и полезным действиям (F1)',
        keywords: 'hotkeys keyboard горячие клавиши справка помощь f1',
        onSelect: _openHotkeysHelp,
      ),
      _SettingsSearchEntry(
        group: 'Действия',
        icon: Icons.sync_rounded,
        title: 'Синхронизировать сейчас',
        subtitle: 'Запустить синхронизацию со всеми сопряжёнными устройствами',
        keywords: 'sync синхронизация запустить обновить сейчас',
        onSelect: _syncNow,
      ),
      _SettingsSearchEntry(
        group: 'Действия',
        icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
        title: paused
            ? 'Возобновить синхронизацию'
            : 'Поставить синхронизацию на паузу',
        subtitle: paused
            ? 'Продолжить автоматическую и ручную синхронизацию'
            : 'Временно приостановить все передачи',
        keywords: 'pause resume пауза возобновить синхронизация',
        onSelect: _togglePause,
      ),
      _SettingsSearchEntry(
        group: 'Действия',
        icon: Icons.lock_outline_rounded,
        title: 'Заблокировать приложение',
        subtitle: 'Закрыть интерфейс PIN-кодом или биометрией',
        keywords: 'lock блокировка заблокировать выход',
        onSelect: _lockApp,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final width = (size.width - 48).clamp(300.0, 560.0).toDouble();
    final height = (size.height - 140).clamp(320.0, 560.0).toDouble();
    final tokens = _query
        .trim()
        .toLowerCase()
        .split(RegExp(r'\s+'))
        .where((token) => token.isNotEmpty)
        .toList(growable: false);
    final entries = _buildEntries()
        .where((entry) => _matches(entry, tokens))
        .toList(growable: false);

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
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
            constraints: const BoxConstraints(maxWidth: 560),
            child: SizedBox(
              width: width,
              height: height,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 8, 12),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: TextField(
                            controller: _controller,
                            autofocus: true,
                            autocorrect: false,
                            textInputAction: TextInputAction.search,
                            onChanged: (value) {
                              setState(() => _query = value);
                            },
                            decoration: InputDecoration(
                              labelText: context.tr('Поиск по настройкам'),
                              prefixIcon: const Icon(Icons.search_rounded),
                              suffixIcon: _query.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip: context.tr('Очистить'),
                                      onPressed: _clear,
                                      icon: const Icon(Icons.clear_rounded),
                                    ),
                            ),
                          ),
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
                    child: entries.isEmpty
                        ? Center(
                            child: Padding(
                              padding: const EdgeInsets.all(24),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: <Widget>[
                                  Icon(
                                    Icons.search_off_rounded,
                                    size: 46,
                                    color: scheme.onSurfaceVariant,
                                  ),
                                  const SizedBox(height: 10),
                                  const Text(
                                    'Ничего не найдено',
                                    textAlign: TextAlign.center,
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'Попробуйте изменить запрос: например, «чат», «бэкап» или «пауза».',
                                    textAlign: TextAlign.center,
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(bottom: 8),
                            itemCount: entries.length,
                            itemBuilder: (context, index) {
                              final entry = entries[index];
                              final showHeader =
                                  index == 0 ||
                                  entries[index - 1].group != entry.group;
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
                                  ListTile(
                                    dense: true,
                                    leading: Icon(
                                      entry.icon,
                                      color: scheme.onSurfaceVariant,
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
                                    onTap: () =>
                                        unawaited(_run(entry.onSelect)),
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
                      vertical: 10,
                    ),
                    child: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            tokens.isEmpty
                                ? 'Выберите раздел или действие'
                                : 'Найдено: ${entries.length}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                        Text(
                          'Ctrl+/',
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
