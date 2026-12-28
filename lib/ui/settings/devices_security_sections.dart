part of 'devices_security_screen.dart';

// ---------------------------------------------------------------------------
// UI-секции экрана «Устройства и безопасность» (вынесены в extension).
// ---------------------------------------------------------------------------

extension _DevicesSecuritySections on _DevicesSecurityScreenState {
  String _accentLabel(String key) {
    switch (key) {
      case 'blue':
        return 'Синий';
      case 'indigo':
        return 'Индиго';
      case 'violet':
        return 'Фиолетовый';
      case 'orange':
        return 'Оранжевый';
      default:
        return 'Бирюзовый';
    }
  }

  Widget _buildAppearanceSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(icon: Icons.palette_outlined, title: 'Оформление'),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Язык интерфейса',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                DropdownButton<String>(
                  value: _language,
                  items: <DropdownMenuItem<String>>[
                    for (final value in AppLanguage.values)
                      DropdownMenuItem<String>(
                        value: value,
                        child: Text(AppLanguage.label(value)),
                      ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      unawaited(_setLanguage(value));
                    }
                  },
                ),
                const Divider(),
                Text(
                  'Тема оформления',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const <ButtonSegment<String>>[
                    ButtonSegment<String>(
                      value: 'system',
                      icon: Icon(Icons.brightness_auto_rounded),
                      label: Text('Системная'),
                    ),
                    ButtonSegment<String>(
                      value: 'light',
                      icon: Icon(Icons.light_mode_outlined),
                      label: Text('Светлая'),
                    ),
                    ButtonSegment<String>(
                      value: 'dark',
                      icon: Icon(Icons.dark_mode_outlined),
                      label: Text('Тёмная'),
                    ),
                  ],
                  selected: <String>{_themeMode},
                  onSelectionChanged: (selection) {
                    unawaited(_setThemeMode(selection.first));
                  },
                ),
                const SizedBox(height: 14),
                Text(
                  'Акцентный цвет',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final entry in lanSyncAccentColors.entries)
                      ChoiceChip(
                        avatar: CircleAvatar(
                          backgroundColor: entry.value,
                          radius: 8,
                        ),
                        label: Text(_accentLabel(entry.key)),
                        selected: _accent == entry.key,
                        onSelected: (_) => unawaited(_setAccent(entry.key)),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                Text(
                  'Студия темы',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () => unawaited(showThemeStudioDialog(context)),
                    icon: const Icon(Icons.auto_awesome_outlined),
                    label: const Text('Открыть студию темы и значков'),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Режим темы, акцент, стиль значков в приложении, плавность анимаций и живой предпросмотр компонентов.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Предпросмотр оформления',
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                ExpressiveSurface(
                  padding: const EdgeInsets.all(14),
                  radius: 18,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          const LanSyncBrandMark(size: 40),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  'LAN Sync',
                                  style: theme.textTheme.titleSmall?.copyWith(
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                                Text(
                                  'Так выглядит интерфейс с выбранным акцентом',
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 12),
                      Row(
                        children: <Widget>[
                          Chip(
                            avatar: Icon(
                              Icons.verified_user_rounded,
                              size: 16,
                              color: scheme.primary,
                            ),
                            label: const Text('Защищено'),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: const LinearProgressIndicator(
                                value: 0.64,
                                minHeight: 6,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  'Выбранные язык, тема и акцент применяются сразу и сохраняются в базе настроек. Тема и язык также доступны в «Настройки → Оформление» на всех устройствах.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildMirrorSection(ThemeData theme, AppServices services) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.notifications_active_outlined,
          title: 'Зеркалирование уведомлений',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (services.isAndroid) ...<Widget>[
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Зеркалировать уведомления Android на ПК',
                    ),
                    subtitle: const Text(
                      'Уведомления приложений телефона приходят на сопряжённый ПК в системный центр уведомлений Windows по E2EE-каналу.',
                    ),
                    value: _mirrorEnabled,
                    onChanged: (value) => _setMirroringEnabled(services, value),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        _mirrorPermission
                            ? Icons.verified_user_rounded
                            : Icons.warning_amber_rounded,
                        color: _mirrorPermission
                            ? scheme.primary
                            : scheme.error,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _mirrorPermission
                              ? 'Доступ к уведомлениям выдан — служба LAN Sync активна.'
                              : 'Доступ к уведомлениям не выдан — без него зеркалирование не работает.',
                          style: theme.textTheme.bodySmall,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: () async {
                        await services.notificationMirror
                            .openListenerSettings();
                        await Future<void>.delayed(
                          const Duration(milliseconds: 500),
                        );
                        await _refreshNotificationMirror();
                      },
                      icon: const Icon(Icons.settings_outlined),
                      label: const Text('Открыть доступ к уведомлениям'),
                    ),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Зеркалировать только важные уведомления',
                    ),
                    subtitle: const Text(
                      'Высокий приоритет, сообщения, звонки, будильники, напоминания и события. '
                      'Остальные уведомления не отправляются на ПК.',
                    ),
                    value: _mirrorImportantOnly,
                    onChanged: (value) =>
                        _setMirrorImportantOnly(services, value),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _notificationIgnoreController,
                    decoration: InputDecoration(
                      labelText: context.tr(
                        'Игнорировать приложения (пакеты или названия через запятую)',
                      ),
                      hintText: context.tr(
                        'com.example.app, Банк, com.google.*',
                      ),
                      prefixIcon: const Icon(Icons.filter_alt_outlined),
                      suffixIcon: IconButton(
                        tooltip: context.tr('Сохранить фильтр'),
                        icon: const Icon(Icons.save_outlined),
                        onPressed: _saveNotificationIgnores,
                      ),
                    ),
                    onSubmitted: (_) => _saveNotificationIgnores(),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'В открывшемся системном списке выберите «LAN Sync — уведомления». Собственные уведомления LAN Sync не зеркалируются. '
                    'На Android 15+ служба доступа к уведомлениям работает без ограничений foreground dataSync.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ] else ...<Widget>[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.notifications_active_outlined,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          'Входящие уведомления с Android-телефона показываются в центре уведомлений Windows (toast). '
                          'На телефоне включите «Зеркалировать уведомления Android на ПК» и выдайте доступ к уведомлениям в разделе «Устройства и безопасность». '
                          'Если ПК не в сети, уведомление будет пропущено без накопления.',
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildAutofillSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.keyboard_alt_outlined,
          title: 'Автозаполнение Android (Autofill)',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Автозаполнение логинов и паролей из Vault',
                  ),
                  subtitle: const Text(
                    'LAN Sync появляется в подсказках над полями входа в других приложениях и браузерах (Android AutofillService). '
                    'Расшифрованные записи хранятся только в памяти и очищаются при блокировке приложения.',
                  ),
                  value: _autofillEnabled,
                  onChanged: _setAutofillEnabled,
                ),
                const SizedBox(height: 6),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      _autofillPermission
                          ? Icons.verified_user_rounded
                          : Icons.warning_amber_rounded,
                      color: _autofillPermission
                          ? scheme.primary
                          : scheme.error,
                      size: 20,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _autofillPermission
                            ? 'Служба автозаполнения LAN Sync выбрана в системе.'
                            : 'Служба автозаполнения LAN Sync ещё не выбрана в системе — нажмите кнопку и выберите LAN Sync в списке.',
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      await NativeBridge.openAutofillSettings();
                      await Future<void>.delayed(
                        const Duration(milliseconds: 500),
                      );
                      await _refreshAutofill();
                    },
                    icon: const Icon(Icons.settings_outlined),
                    label: const Text('Выбрать службу'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildConflictPolicySection(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.merge_type_rounded,
          title: 'Конфликты файлов',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Политика при одновременном изменении файла с одинаковым именем на двух устройствах (двусторонняя синхронизация). '
                  'Для ручных копий и фоновой синхронизации правило применяется автоматически.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                DropdownButton<String>(
                  value: _conflictPolicy,
                  isExpanded: true,
                  items: const <DropdownMenuItem<String>>[
                    DropdownMenuItem<String>(
                      value: 'keepBoth',
                      child: Text(
                        'Сохранять обе копии (конфликтный файл)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem<String>(
                      value: 'preferLocal',
                      child: Text(
                        'Оставлять локальную версию',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    DropdownMenuItem<String>(
                      value: 'preferRemote',
                      child: Text(
                        'Заменять удалённой версией (локальная в корзину)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      unawaited(_setConflictPolicy(value));
                    }
                  },
                ),
                const SizedBox(height: 14),
                TextField(
                  controller: _maxFileSizeController,
                  keyboardType: TextInputType.number,
                  onSubmitted: (_) => _saveMaxFileSize(),
                  decoration: InputDecoration(
                    labelText: context.tr(
                      'Лимит размера принимаемого файла (МБ, 0 — без лимита)',
                    ),
                    prefixIcon: const Icon(Icons.straighten_rounded),
                    suffixIcon: IconButton(
                      tooltip: context.tr('Сохранить'),
                      icon: const Icon(Icons.save_outlined),
                      onPressed: _saveMaxFileSize,
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Файлы больше указанного размера не будут приниматься этим устройством (отправка и удалённый проводник не ограничиваются). 0 — без лимита.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWebAccessSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.public_rounded,
          title: 'Веб-доступ и гостевой приём файлов',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Встроенный веб-кабинет 2.0 (PWA) открывается в браузере любого устройства в локальной сети '
                  '(или через VPN/проброс порта ${WebAccessService.defaultPort}/TCP): дерево папок, превью изображений и текста, '
                  'drag&drop нескольких файлов с прогрессом, управление share-ссылками, вход по QR-коду и HTTPS (TLS). '
                  'Доступ защищён случайным токеном и HttpOnly-cookie после QR-входа.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Включить веб-доступ (браузерный кабинет)'),
                  subtitle: const Text(
                    'Слушает TCP-порт на всех сетевых интерфейсах, пока LAN Sync запущен.',
                  ),
                  value: _webEnabled,
                  onChanged: _webBusy
                      ? null
                      : (value) => unawaited(_toggleWebAccess(value)),
                ),
                if (_webEnabled && _webUrls.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: SelectableText(
                          'Токен доступа: ${_showWebToken ? _webToken : maskSecret(_webToken)}',
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 12,
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: _showWebToken
                            ? context.tr('Скрыть')
                            : context.tr('Показать'),
                        icon: Icon(
                          _showWebToken
                              ? Icons.visibility_off_rounded
                              : Icons.visibility_rounded,
                          size: 18,
                        ),
                        onPressed: _toggleWebTokenVisibility,
                      ),
                      IconButton(
                        tooltip: context.tr('Скопировать'),
                        icon: const Icon(Icons.copy_rounded, size: 18),
                        onPressed: () async {
                          await Clipboard.setData(
                            ClipboardData(text: _webToken),
                          );
                          _snack('Токен веб-доступа скопирован.');
                        },
                      ),
                    ],
                  ),
                  for (final url in _webUrls)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: <Widget>[
                          Expanded(
                            child: SelectableText(
                              _showWebToken || _webToken.isEmpty
                                  ? url
                                  : url.replaceAll(
                                      _webToken,
                                      maskSecret(_webToken),
                                    ),
                              style: const TextStyle(
                                fontFamily: 'monospace',
                                fontSize: 12,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: context.tr('Скопировать'),
                            icon: const Icon(Icons.copy_rounded, size: 18),
                            onPressed: () async {
                              await Clipboard.setData(ClipboardData(text: url));
                              _snack('Ссылка веб-доступа скопирована.');
                            },
                          ),
                        ],
                      ),
                    ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: _webBusy
                            ? null
                            : () => unawaited(_regenerateWebToken()),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Обновить токен'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _webBusy
                            ? null
                            : () async {
                                await Clipboard.setData(
                                  ClipboardData(text: _webUrls.join('\n')),
                                );
                                _snack('Ссылки веб-доступа скопированы.');
                              },
                        icon: const Icon(Icons.copy_all_rounded),
                        label: const Text('Копировать все ссылки'),
                      ),
                    ],
                  ),
                ],
                const Divider(),
                Text(
                  'Гостевой режим «Отправить рядом»: временная сессия на 5 минут с одноразовым 6-значным кодом и QR. '
                  'Гость открывает страницу в браузере и загружает файлы без сопряжения; они сохраняются в «Загрузки/LAN Sync Guest».',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                FilledButton.tonalIcon(
                  onPressed: _webBusy ? null : _startGuestSession,
                  icon: const Icon(Icons.qr_code_2_rounded),
                  label: const Text('Гостевой приём файлов (5 минут)'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 8),
        _WebAccessProCard(onChanged: () => _refreshWebAccess()),
      ],
    );
  }

  Widget _buildSettingsBackupSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.settings_backup_restore_rounded,
          title: 'Резервная копия настроек',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Экспорт и импорт параметров лимитов, правил категорий, Ignore-списка, доверенных Wi-Fi сетей и '
                  'пользовательских настроек (язык, тема, уведомления, чат, конфликты, тихие часы). '
                  'Пароли Vault, контакты и ключи устройств в файл не включаются.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: _settingsBusy ? null : _exportSettingsBackup,
                      icon: const Icon(Icons.file_download_outlined),
                      label: const Text('Экспорт настроек'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _settingsBusy ? null : _importSettingsBackup,
                      icon: const Icon(Icons.file_upload_outlined),
                      label: const Text('Импорт настроек'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildQuietHoursSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.bedtime_outlined,
          title: 'Расписание и тихие часы',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Не запускать автосинхронизацию в тихие часы',
                  ),
                  subtitle: const Text(
                    'Ручная синхронизация и передачи по требованию продолжают работать. '
                    'Интервал может переходить через полночь (например, 22:00–07:00).',
                  ),
                  value: _quietEnabled,
                  onChanged: _setQuietEnabled,
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text('Начало:', style: theme.textTheme.bodyMedium),
                    OutlinedButton.icon(
                      onPressed: () => _pickQuietTime(isStart: true),
                      icon: const Icon(Icons.bedtime_rounded),
                      label: Text(_quietStart),
                    ),
                    Text('Окончание:', style: theme.textTheme.bodyMedium),
                    OutlinedButton.icon(
                      onPressed: () => _pickQuietTime(isStart: false),
                      icon: const Icon(Icons.wb_sunny_outlined),
                      label: Text(_quietEnd),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Text(
                  'Дни автосинхронизации:',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    for (var weekday = 1; weekday <= 7; weekday++)
                      FilterChip(
                        label: Text(_weekdayLabel(weekday)),
                        selected: (_syncDaysMask & (1 << (weekday - 1))) != 0,
                        onSelected: (_) => unawaited(_toggleSyncDay(weekday)),
                      ),
                  ],
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Автосинхронизация только на зарядке'),
                  subtitle: const Text(
                    'Ручная синхронизация продолжает работать; автосинхронизация ждёт подключения питания.',
                  ),
                  value: _syncOnlyWhileCharging,
                  onChanged: (value) =>
                      unawaited(_setSyncOnlyWhileCharging(value)),
                ),
                const SizedBox(height: 4),
                Text(
                  'Профили ограничений:',
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_applySyncProfile('economy')),
                      icon: const Icon(Icons.battery_saver_rounded),
                      label: const Text('Экономия'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_applySyncProfile('balanced')),
                      icon: const Icon(Icons.balance_rounded),
                      label: const Text('Баланс'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => unawaited(_applySyncProfile('max')),
                      icon: const Icon(Icons.bolt_rounded),
                      label: const Text('Максимум'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'В тихие часы и дни вне расписания автосинхронизация (таймер, watcher и фоновая служба) откладывается; '
                  'на дашборде появится уведомление. Ручная синхронизация работает всегда.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildWifiDirectSection(ThemeData theme) {
    final scheme = theme.colorScheme;
    final connection = _p2pConnection;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        const _SectionHeader(
          icon: Icons.wifi_tethering_rounded,
          title: 'Wi-Fi Direct (без роутера)',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Прямое P2P-соединение Android-устройств без роутера (Wi-Fi Direct, WPS PBC). '
                  'После создания группы используйте IP владельца группы (обычно 192.168.49.1) для подключения по IP или сопряжения.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                if (connection.connected) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      'Группа: ${connection.networkName ?? '—'} · IP владельца: ${connection.groupOwnerAddress ?? 'уточняется'} · '
                      'Роль: ${connection.isGroupOwner ? 'владелец группы' : 'клиент'}'
                      '${connection.clients.isEmpty ? '' : ' · Клиенты: ${connection.clients.join(', ')}'}',
                      style: TextStyle(color: scheme.onPrimaryContainer),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: _p2pBusy ? null : _discoverWifiDirect,
                      icon: Icon(
                        _p2pBusy
                            ? Icons.hourglass_top_rounded
                            : Icons.radar_rounded,
                      ),
                      label: Text(_p2pBusy ? 'Поиск…' : 'Найти устройства'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _p2pBusy ? null : _refreshWifiDirect,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Проверить состояние'),
                    ),
                    if (connection.connected)
                      FilledButton.tonalIcon(
                        onPressed: () => _connectToP2pOwner(connection),
                        icon: const Icon(Icons.lan_outlined),
                        label: const Text('Подключиться по IP владельца'),
                      ),
                    if (connection.connected)
                      OutlinedButton.icon(
                        onPressed: _disconnectWifiDirect,
                        icon: const Icon(Icons.link_off_rounded),
                        label: const Text('Отключиться'),
                      ),
                  ],
                ),
                if (_p2pStatus != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(_p2pStatus!, style: theme.textTheme.bodySmall),
                ] else if (_p2pSearched &&
                    !_p2pBusy &&
                    _p2pPeers.isEmpty) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    'Устройства Wi-Fi Direct не найдены. Убедитесь, что на втором устройстве включён Wi-Fi.',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
                if (_p2pPeers.isNotEmpty) ...<Widget>[
                  const Divider(),
                  for (final peer in _p2pPeers)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.wifi_rounded),
                      title: Text(peer.name),
                      subtitle: Text('${peer.address} · ${peer.statusLabel}'),
                      trailing: FilledButton.tonal(
                        onPressed: _p2pBusy || peer.status == 3
                            ? null
                            : () => _connectWifiDirect(peer),
                        child: Text(
                          peer.status == 3 ? 'Подключено' : 'Подключиться',
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _WebAccessProCard extends ConsumerStatefulWidget {
  const _WebAccessProCard({required this.onChanged});

  final Future<void> Function() onChanged;

  @override
  ConsumerState<_WebAccessProCard> createState() => _WebAccessProCardState();
}

class _WebAccessProCardState extends ConsumerState<_WebAccessProCard> {
  bool _tls = false;
  bool _busy = false;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final service = ref.read(appServicesProvider).webAccess;
      final tls = await service.isTlsEnabled();
      if (mounted) {
        setState(() {
          _tls = tls;
          _error = service.lastTlsError;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _toggleTls(bool enabled) async {
    if (_busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = ref.read(appServicesProvider).webAccess;
      final ok = await service.setTlsEnabled(enabled);
      if (ok) {
        await widget.onChanged();
      }
      final effectiveTls = ok ? enabled : await service.isTlsEnabled();
      if (!mounted) {
        return;
      }
      setState(() {
        _tls = effectiveTls;
        _error = ok
            ? null
            : (service.lastTlsError ?? 'Не удалось применить HTTPS');
      });
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                ok
                    ? (enabled
                          ? 'HTTPS (TLS) включён: используется самоподписанный сертификат.'
                          : 'HTTPS выключен, веб-кабинет работает по HTTP.')
                    : 'Не удалось включить HTTPS: ${service.lastTlsError ?? 'ошибка'}',
              ),
            ),
          );
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$error';
        });
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _openQrLogin() async {
    await showDialog<void>(
      context: context,
      builder: (_) => const _WebQrLoginDialog(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Безопасность и быстрый вход',
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'HTTPS использует самоподписанный сертификат (EC P-256) для локальной сети: браузер покажет предупреждение '
              'при первом открытии. QR-вход создаёт одноразовую ссылку на 2 минуты и после входа устанавливает HttpOnly-cookie.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            if (_loading)
              const LinearProgressIndicator()
            else ...<Widget>[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                secondary: Icon(
                  _tls ? Icons.lock_rounded : Icons.lock_open_rounded,
                  color: _tls ? scheme.primary : scheme.onSurfaceVariant,
                ),
                title: const Text('HTTPS (TLS, самоподписанный сертификат)'),
                subtitle: Text(
                  _tls
                      ? 'Веб-кабинет работает по HTTPS; ссылки используют https://'
                      : 'Веб-кабинет работает по HTTP; включите для шифрования трафика браузера',
                ),
                value: _tls,
                onChanged: _busy
                    ? null
                    : (value) => unawaited(_toggleTls(value)),
              ),
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    _error!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    onPressed: _busy ? null : _openQrLogin,
                    icon: const Icon(Icons.qr_code_2_rounded),
                    label: const Text('QR-код для входа с телефона'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => unawaited(_load()),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Проверить статус TLS'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _WebQrLoginDialog extends ConsumerStatefulWidget {
  const _WebQrLoginDialog();

  @override
  ConsumerState<_WebQrLoginDialog> createState() => _WebQrLoginDialogState();
}

class _WebQrLoginDialogState extends ConsumerState<_WebQrLoginDialog> {
  WebQrLogin? _login;
  bool _busy = true;
  String? _error;
  Duration _remaining = Duration.zero;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    unawaited(_generate());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _generate() async {
    _timer?.cancel();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final service = ref.read(appServicesProvider).webAccess;
      final login = await service.createQrLogin();
      if (!mounted) {
        return;
      }
      setState(() {
        _login = login;
        _remaining = login.expiresAt.difference(DateTime.now().toUtc());
        if (_remaining.isNegative) {
          _remaining = Duration.zero;
        }
        _busy = false;
      });
      _timer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          return;
        }
        final left = _login == null
            ? Duration.zero
            : _login!.expiresAt.difference(DateTime.now().toUtc());
        setState(() => _remaining = left.isNegative ? Duration.zero : left);
        if (left.isNegative) {
          _timer?.cancel();
        }
      });
    } on StateError catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = error.message.toString();
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$error';
        });
      }
    }
  }

  String _countdown(Duration d) {
    final total = d.inSeconds;
    final m = (total ~/ 60).toString().padLeft(2, '0');
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final login = _login;
    final expired = _remaining <= Duration.zero;
    return AlertDialog(
      icon: const Icon(Icons.qr_code_2_rounded),
      title: const Text('QR-код для входа в веб-кабинет'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              const Text(
                'Отсканируйте QR-код камерой телефона — откроется веб-кабинет LAN Sync. '
                'Ссылка одноразовая и действует 2 минуты; после входа браузер получит HttpOnly-cookie.',
              ),
              const SizedBox(height: 12),
              if (_busy)
                const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator(),
                  ),
                )
              else if (_error != null)
                Text(
                  _error!,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.error,
                  ),
                )
              else if (login != null &&
                  login.primaryUrl.isNotEmpty &&
                  !expired) ...<Widget>[
                Center(
                  child: Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: QrImageView(
                      data: login.primaryUrl,
                      version: QrVersions.auto,
                      size: 220,
                      backgroundColor: Colors.white,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                SelectableText(
                  login.primaryUrl,
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 11),
                ),
                const SizedBox(height: 6),
                Text(
                  'Действует ещё ${_countdown(_remaining)}',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ] else if (login != null) ...<Widget>[
                Icon(Icons.timer_off_outlined, size: 40, color: scheme.error),
                const SizedBox(height: 8),
                Text(
                  'Срок действия QR-кода истёк. Сгенерируйте новый.',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _generate,
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Сгенерировать новый'),
                  ),
                  if (login != null && login.primaryUrl.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: login.primaryUrl),
                        );
                        if (context.mounted) {
                          ScaffoldMessenger.maybeOf(context)
                            ?..hideCurrentSnackBar()
                            ..showSnackBar(
                              const SnackBar(
                                content: Text('Ссылка QR-входа скопирована'),
                              ),
                            );
                        }
                      },
                      icon: const Icon(Icons.copy_rounded, size: 18),
                      label: const Text('Копировать ссылку'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}
