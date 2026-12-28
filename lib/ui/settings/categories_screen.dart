/// Экран «Категории и папки»: режим сканирования, направления, Ignore-список, лимиты.
library;

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/auth/auth_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/native_bridge.dart';
import '../providers.dart';
import 'trash_dialog.dart';

class CategoriesScreen extends ConsumerStatefulWidget {
  const CategoriesScreen({super.key});

  @override
  ConsumerState<CategoriesScreen> createState() => _CategoriesScreenState();
}

class _CategoriesScreenState extends ConsumerState<CategoriesScreen> {
  final TextEditingController _patternController = TextEditingController();
  ScanMode _mode = ScanMode.defaultAll;
  String _rootFolder = '';
  bool _layoutByDate = true;
  bool _prefsLoaded = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadPrefs();
    });
  }

  @override
  void dispose() {
    _patternController.dispose();
    super.dispose();
  }

  Future<void> _loadPrefs() async {
    final services = ref.read(appServicesProvider);
    final mode = await services.scanner.loadScanMode();
    final root = await services.scanner.resolveRootFolderPath();
    final layout =
        (await services.db.getKv(KvKeys.layoutByDate, defaultValue: 'true')) !=
        'false';
    if (mounted) {
      setState(() {
        _mode = mode;
        _rootFolder = root;
        _layoutByDate = layout;
        _prefsLoaded = true;
      });
    }
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _setMode(ScanMode mode) async {
    final services = ref.read(appServicesProvider);
    await services.scanner.saveScanMode(mode);
    if (mounted) {
      setState(() {
        _mode = mode;
      });
    }
  }

  Future<void> _toggleLayout(bool value) async {
    final services = ref.read(appServicesProvider);
    await services.db.setKv(KvKeys.layoutByDate, value ? 'true' : 'false');
    if (mounted) {
      setState(() {
        _layoutByDate = value;
      });
    }
  }

  Future<String?> _pickDirectoryPath({
    String? dialogTitle,
    String? initialDirectory,
  }) async {
    // На Android используется нативный ACTION_OPEN_DOCUMENT_TREE с преобразованием
    // SAF document tree в реальный путь файловой системы (см. MainActivity.pickDirectory).
    if (NativeBridge.isAndroid) {
      return NativeBridge.pickDirectory();
    }
    final directory = await FilePicker.pickDirectory(
      dialogTitle: dialogTitle,
      initialDirectory: initialDirectory,
    );
    if (directory == null) {
      return null;
    }
    if (directory.scheme == 'file') {
      return directory.toFilePath();
    }
    return Uri.decodeComponent(directory.path);
  }

  Future<void> _pickRootFolder() async {
    try {
      final path = await _pickDirectoryPath(
        dialogTitle: 'Выберите корневую папку ПК для синхронизации',
        initialDirectory: _rootFolder.isEmpty ? null : _rootFolder,
      );
      if (path == null || path.trim().isEmpty) {
        return;
      }
      final services = ref.read(appServicesProvider);
      await services.db.setKv(KvKeys.rootFolderPath, path);
      if (mounted) {
        setState(() {
          _rootFolder = path;
        });
      }
      _snack('Корневая папка ПК сохранена: $path');
    } catch (error) {
      _snack('Не удалось выбрать папку: $error');
    }
  }

  Future<void> _addFolder() async {
    try {
      final path = await _pickDirectoryPath(
        dialogTitle: 'Выберите папку для синхронизации',
      );
      if (path == null || path.trim().isEmpty || !mounted) {
        return;
      }
      final choice = await showDialog<_FolderChoice>(
        context: context,
        builder: (dialogContext) => const _AddFolderDialog(),
      );
      if (choice == null) {
        return;
      }
      final services = ref.read(appServicesProvider);
      await services.db.addRule(
        category: choice.category,
        sourcePath: path,
        targetSubpath: choice.targetSubpath,
        direction: SyncDirection.bidirectional.name,
        enabled: true,
      );
      _snack('Папка добавлена: $path (${choice.category.label})');
    } catch (error) {
      _snack('Не удалось добавить папку: $error');
    }
  }

  Future<void> _setAllSyncDeletions(bool value) async {
    final services = ref.read(appServicesProvider);
    for (final category in FileCategory.values) {
      if (!category.isFileCategory) {
        continue;
      }
      await services.db.setCategoryRule(category, syncDeletions: value);
    }
  }

  Future<void> _updateSettings(AppSettingsCompanion patch) async {
    final services = ref.read(appServicesProvider);
    await services.db.updateSettings(patch);
    await services.engine.reloadSettings();
  }

  Future<void> _addPattern() async {
    final pattern = _patternController.text.trim();
    if (pattern.isEmpty) {
      return;
    }
    final services = ref.read(appServicesProvider);
    await services.db.addIgnorePattern(pattern);
    _patternController.clear();
    _snack('Шаблон добавлен в Ignore-список: $pattern');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final rules = ref.watch(rulesProvider).asData?.value ?? const <SyncRule>[];
    final settings = ref.watch(settingsProvider).asData?.value;
    final patterns =
        ref.watch(ignorePatternsProvider).asData?.value ??
        const <IgnorePatternRow>[];
    final authState =
        ref.watch(authStateProvider).asData?.value ?? services.auth.state;
    final customRules = rules
        .where((rule) => rule.sourcePath.trim().isNotEmpty)
        .toList(growable: false);

    return ListView(
      padding: const EdgeInsets.all(16),
      children: <Widget>[
        _SectionHeader(
          icon: Icons.tune_rounded,
          title: 'Режим сканирования и корневая папка',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Режим «По умолчанию (Всё)» автоматически отслеживает стандартные папки выбранных категорий '
                  '${services.isWindows ? 'внутри корневой папки ПК' : '(/storage/emulated/0/DCIM, Pictures, Movies, Download, Documents)'}. '
                  'Режим «Выборочно» использует только добавленные вручную папки.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 14),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<ScanMode>(
                    showSelectedIcon: false,
                    segments: const <ButtonSegment<ScanMode>>[
                      ButtonSegment<ScanMode>(
                        value: ScanMode.defaultAll,
                        icon: Icon(Icons.auto_awesome_motion_outlined),
                        label: Text('По умолчанию (Всё)'),
                      ),
                      ButtonSegment<ScanMode>(
                        value: ScanMode.selective,
                        icon: Icon(Icons.folder_special_outlined),
                        label: Text('Выборочно'),
                      ),
                    ],
                    selected: <ScanMode>{_mode},
                    onSelectionChanged: (selection) =>
                        _setMode(selection.first),
                  ),
                ),
                if (!_prefsLoaded) ...<Widget>[
                  const SizedBox(height: 12),
                  const LinearProgressIndicator(),
                ],
                if (services.isWindows) ...<Widget>[
                  const SizedBox(height: 18),
                  Text(
                    'Корневая папка ПК',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 12,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      SelectableText(
                        _rootFolder.isEmpty ? 'Не выбрана' : _rootFolder,
                        style: theme.textTheme.bodyMedium,
                      ),
                      OutlinedButton.icon(
                        onPressed: _pickRootFolder,
                        icon: const Icon(Icons.folder_open_rounded),
                        label: const Text('Выбрать папку…'),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text(
                      'Раскладывать файлы по датам [ГГГГ]/[ММ]',
                    ),
                    subtitle: const Text(
                      'Шаблон по умолчанию: [КорневаяПапка]/[Категория]/[ГГГГ]/[ММ]/имя_файла',
                    ),
                    value: _layoutByDate,
                    onChanged: _toggleLayout,
                  ),
                ],
              ],
            ),
          ),
        ),
        const _SectionHeader(
          icon: Icons.category_outlined,
          title: 'Категории и направления',
        ),
        for (final category in FileCategory.values)
          _buildCategoryCard(context, services, rules, category),
        _buildCustomFoldersCard(context, services, customRules),
        const _SectionHeader(
          icon: Icons.delete_sweep_outlined,
          title: 'Политика удаления и корзина версий',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Синхронизировать удаления'),
                  subtitle: const Text(
                    'По умолчанию ВЫКЛ: удаление файла на одном устройстве не удаляет уже переданную копию на другом. '
                    'При включении старые и удаляемые копии на ПК переносятся в скрытую папку .lansync_trash и хранятся заданный срок.',
                  ),
                  value: rules.any(
                    (rule) =>
                        rule.syncDeletions &&
                        fileCategoryFromWire(rule.category).isFileCategory,
                  ),
                  onChanged: _setAllSyncDeletions,
                ),
                if (services.isWindows) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    'Локальная корзина версий хранит перезаписанные и удалённые копии файлов вместе с исходными путями. '
                    'Любую версию можно вернуть на прежнее место; по истечении срока хранения записи удаляются автоматически.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  OutlinedButton.icon(
                    onPressed: () => showDialog<void>(
                      context: context,
                      builder: (dialogContext) => const TrashDialog(),
                    ),
                    icon: const Icon(Icons.restore_from_trash_rounded),
                    label: const Text(
                      'Открыть корзину версий (.lansync_trash)',
                    ),
                  ),
                ] else ...<Widget>[
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      'Корзина версий .lansync_trash хранится на ПК; файлы, удаляемые на смартфоне, удаляются без корзины.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        const _SectionHeader(
          icon: Icons.filter_alt_outlined,
          title: 'Ignore-список (фильтры исключений)',
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  'Временные, системные и кэш-файлы (.tmp, .crdownload, .part, Thumbs.db, desktop.ini, .nomedia, миниатюры мессенджеров и системные кэши) игнорируются по умолчанию. '
                  'Шаблоны поддерживают *, ? и **/. Каталоги с файлом .nomedia пропускаются целиком.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    Expanded(
                      child: TextField(
                        controller: _patternController,
                        onSubmitted: (_) => _addPattern(),
                        decoration: InputDecoration(
                          labelText: context.tr(
                            'Новый шаблон, например *.bak или **/cache/**',
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    FilledButton.icon(
                      onPressed: _addPattern,
                      icon: const Icon(Icons.add_rounded),
                      label: const Text('Добавить'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                for (final pattern in patterns)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Wrap(
                      spacing: 8,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          pattern.pattern,
                          style: const TextStyle(fontFamily: 'monospace'),
                        ),
                        if (pattern.isDefault)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: scheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'по умолчанию',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                      ],
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Switch(
                          value: pattern.enabled,
                          onChanged: (value) => services.db
                              .setIgnorePatternEnabled(pattern.id, value),
                        ),
                        IconButton(
                          tooltip: context.tr('Удалить шаблон'),
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () =>
                              services.db.deleteIgnorePattern(pattern.id),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const _SectionHeader(
          icon: Icons.tune_rounded,
          title: 'Пороговые значения и лимиты',
        ),
        if (settings == null)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: LinearProgressIndicator(),
            ),
          )
        else
          _buildLimitsCard(context, services, settings, authState),
        const SizedBox(height: 24),
      ],
    );
  }

  Widget _buildCategoryCard(
    BuildContext context,
    AppServices services,
    List<SyncRule> rules,
    FileCategory category,
  ) {
    final theme = Theme.of(context);
    final rule = findRuleForCategory(rules, category);
    final direction = SyncDirectionX.parse(
      rule?.direction ?? SyncDirection.bidirectional.name,
    );
    final enabled = rule?.enabled ?? false;
    final descriptions = <FileCategory, String>{
      FileCategory.photos: 'Изображения .jpg, .jpeg, .png, .heic, .webp, .dng, .raw из галереи, строго исключая папки скриншотов. EXIF и дата создания сохраняются.',
      FileCategory.screenshots: 'Папки Screenshots (Pictures/Screenshots, DCIM/Screenshots) и файлы Screenshot_* всегда классифицируются как скриншоты, а не фото.',
      FileCategory.videos: 'Видео .mp4, .mov, .mkv, .avi, .webm, .3gp. Потоковая чанковая передача по 2 МБ без загрузки всего файла в ОЗУ.',
      FileCategory.documents: 'Документы .pdf, .doc, .docx, .xls, .xlsx, .pptx, .txt, .md, .csv, .rtf, .odt из Downloads, Documents и пользовательских директорий.',
      FileCategory.contacts: 'Адресная книга Android ↔ локальная БД и .vcf-резервные копии Windows. Слияние по ID/телефону без дубликатов, побеждает свежий updatedAt.',
      FileCategory.passwords: 'Встроенный Vault (AES-256-GCM): слияние записей по id и updatedAt, экспорт CSV (Chrome/Edge) и зашифрованный .lsyncvault.',
      FileCategory.custom: 'Любые файлы из добавленных вручную папок (см. раздел «Добавленные папки» ниже).',
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                category.label,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: Text(descriptions[category] ?? ''),
              value: enabled,
              onChanged: (value) =>
                  services.db.setCategoryRule(category, enabled: value),
            ),
            const SizedBox(height: 4),
            Text('Направление синхронизации', style: theme.textTheme.bodySmall),
            const SizedBox(height: 6),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<SyncDirection>(
                showSelectedIcon: false,
                segments: const <ButtonSegment<SyncDirection>>[
                  ButtonSegment<SyncDirection>(
                    value: SyncDirection.phoneToPc,
                    icon: Icon(Icons.arrow_forward_rounded),
                    label: Text('Телефон → ПК'),
                  ),
                  ButtonSegment<SyncDirection>(
                    value: SyncDirection.pcToPhone,
                    icon: Icon(Icons.arrow_back_rounded),
                    label: Text('ПК → Телефон'),
                  ),
                  ButtonSegment<SyncDirection>(
                    value: SyncDirection.bidirectional,
                    icon: Icon(Icons.sync_alt_rounded),
                    label: Text('Телефон ↔ ПК'),
                  ),
                ],
                selected: <SyncDirection>{direction},
                onSelectionChanged: (selection) => services.db.setCategoryRule(
                  category,
                  direction: selection.first.name,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCustomFoldersCard(
    BuildContext context,
    AppServices services,
    List<SyncRule> customRules,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Добавленные папки (выборочный режим и произвольные папки)',
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'LAN Sync отслеживает указанные папки на этом устройстве и принимает в них файлы согласно направлению категории. '
              'На Windows корневая папка и раскладка по датам применяются к файлам, принимаемым от смартфона.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            if (customRules.isEmpty)
              Text(
                'Пока не добавлено ни одной папки.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            for (final rule in customRules)
              Container(
                margin: const EdgeInsets.only(bottom: 10),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const Icon(Icons.folder_outlined, size: 20),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                rule.sourcePath,
                                style: theme.textTheme.bodyMedium?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                '${fileCategoryFromWire(rule.category).label}'
                                '${rule.targetSubpath.trim().isEmpty ? '' : ' → ${rule.targetSubpath}'}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: rule.enabled,
                          onChanged: (value) => services.db.updateRule(
                            rule.id,
                            SyncRulesCompanion(enabled: Value(value)),
                          ),
                        ),
                        IconButton(
                          tooltip: context.tr('Удалить папку из синхронизации'),
                          icon: const Icon(Icons.delete_outline_rounded),
                          onPressed: () => services.db.deleteRule(rule.id),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 16,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Text(
                              'Направление:',
                              style: theme.textTheme.bodySmall,
                            ),
                            const SizedBox(width: 8),
                            DropdownButton<SyncDirection>(
                              value: SyncDirectionX.parse(rule.direction),
                              isDense: true,
                              items: <DropdownMenuItem<SyncDirection>>[
                                for (final direction in SyncDirection.values)
                                  DropdownMenuItem<SyncDirection>(
                                    value: direction,
                                    child: Text(direction.label),
                                  ),
                              ],
                              onChanged: (value) {
                                if (value != null) {
                                  services.db.updateRule(
                                    rule.id,
                                    SyncRulesCompanion(
                                      direction: Value(value.name),
                                    ),
                                  );
                                }
                              },
                            ),
                          ],
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Switch(
                              value: rule.syncDeletions,
                              onChanged: (value) => services.db.updateRule(
                                rule.id,
                                SyncRulesCompanion(syncDeletions: Value(value)),
                              ),
                            ),
                            const SizedBox(width: 4),
                            Text(
                              'Синхронизировать удаления',
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            OutlinedButton.icon(
              onPressed: _addFolder,
              icon: const Icon(Icons.create_new_folder_outlined),
              label: const Text('Добавить папку…'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLimitsCard(
    BuildContext context,
    AppServices services,
    AppSetting settings,
    AuthState authState,
  ) {
    final theme = Theme.of(context);
    final compact = settings.clipboardAutoClearSeconds;
    final clipboardOptions = <int>{15, 30, compact, 60}.toList()..sort();
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Wrap(
              spacing: 24,
              runSpacing: 16,
              children: <Widget>[
                _DropdownSetting<int>(
                  label: 'Порог заряда батареи для паузы',
                  value: settings.batteryThreshold,
                  items: const <int>[10, 15, 20, 25, 30, 50],
                  labelBuilder: (value) => '$value%',
                  onChanged: (value) {
                    if (value != null) {
                      _updateSettings(
                        AppSettingsCompanion(batteryThreshold: Value(value)),
                      );
                    }
                  },
                ),
                _DropdownSetting<int>(
                  label: 'Порог свободного места на диске',
                  value: settings.diskSpaceThresholdMb,
                  items: const <int>[512, 1024, 2048, 4096, 8192],
                  labelBuilder: (value) =>
                      '${(value / 1024).toStringAsFixed(value % 1024 == 0 ? 0 : 1)} ГБ ($value МБ)',
                  onChanged: (value) {
                    if (value != null) {
                      _updateSettings(
                        AppSettingsCompanion(
                          diskSpaceThresholdMb: Value(value),
                        ),
                      );
                    }
                  },
                ),
                _DropdownSetting<int>(
                  label: 'Лимит скорости передачи',
                  value: settings.bandwidthLimitMbPerSec,
                  items: const <int>[0, 10, 20, 30],
                  labelBuilder: (value) =>
                      value == 0 ? 'Без лимита' : '$value МБ/с',
                  onChanged: (value) {
                    if (value != null) {
                      _updateSettings(
                        AppSettingsCompanion(
                          bandwidthLimitMbPerSec: Value(value),
                        ),
                      );
                    }
                  },
                ),
                _DropdownSetting<int>(
                  label: 'Срок хранения в .lansync_trash',
                  value: settings.trashRetentionDays,
                  items: const <int>[14, 30],
                  labelBuilder: (value) => '$value дней',
                  onChanged: (value) {
                    if (value != null) {
                      _updateSettings(
                        AppSettingsCompanion(trashRetentionDays: Value(value)),
                      );
                    }
                  },
                ),
                _DropdownSetting<int>(
                  label: 'Автоочистка буфера обмена',
                  value: settings.clipboardAutoClearSeconds,
                  items: clipboardOptions,
                  labelBuilder: (value) => '$value секунд',
                  onChanged: (value) {
                    if (value != null) {
                      _updateSettings(
                        AppSettingsCompanion(
                          clipboardAutoClearSeconds: Value(value),
                        ),
                      );
                    }
                  },
                ),
                _DropdownSetting<int>(
                  label: 'Автоблокировка приложения',
                  value: authState.lockTimeoutMinutes,
                  items: const <int>[0, 1, 5],
                  labelBuilder: (value) {
                    switch (value) {
                      case 0:
                        return 'Сразу при уходе в фон';
                      case 1:
                        return '1 минута';
                      default:
                        return '$value минут';
                    }
                  },
                  onChanged: (value) {
                    if (value != null) {
                      services.auth.setLockTimeoutMinutes(value);
                    }
                  },
                ),
              ],
            ),
            const SizedBox(height: 12),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Синхронизировать видео только на зарядке'),
              subtitle: const Text(
                'Видео не передаётся и не принимается, пока смартфон/ПК не подключён к источнику питания.',
              ),
              value: settings.syncVideoOnlyWhileCharging,
              onChanged: (value) {
                _updateSettings(
                  AppSettingsCompanion(
                    syncVideoOnlyWhileCharging: Value(value),
                  ),
                );
              },
            ),
            Text(
              'Текущая раскладка и лимиты применяются со следующего файла/запуска синхронизации.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({required this.icon, required this.title});

  final IconData icon;
  final String title;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 20, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _DropdownSetting<T> extends StatelessWidget {
  const _DropdownSetting({
    required this.label,
    required this.value,
    required this.items,
    required this.labelBuilder,
    required this.onChanged,
  });

  final String label;
  final T value;
  final List<T> items;
  final String Function(T value) labelBuilder;
  final ValueChanged<T?> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final safeValue = items.contains(value) ? value : items.first;
    return SizedBox(
      width: 236,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            label,
            style: theme.textTheme.bodyMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          DropdownButton<T>(
            value: safeValue,
            isExpanded: true,
            items: <DropdownMenuItem<T>>[
              for (final item in items)
                DropdownMenuItem<T>(
                  value: item,
                  child: Text(
                    labelBuilder(item),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
            onChanged: onChanged,
          ),
        ],
      ),
    );
  }
}

class _FolderChoice {
  const _FolderChoice({required this.category, required this.targetSubpath});

  final FileCategory category;
  final String targetSubpath;
}

class _AddFolderDialog extends StatefulWidget {
  const _AddFolderDialog();

  @override
  State<_AddFolderDialog> createState() => _AddFolderDialogState();
}

class _AddFolderDialogState extends State<_AddFolderDialog> {
  FileCategory _category = FileCategory.custom;
  final TextEditingController _subpathController = TextEditingController();

  @override
  void dispose() {
    _subpathController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Параметры папки'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const Text('Категория файлов в выбранной папке:'),
          const SizedBox(height: 8),
          DropdownButtonFormField<FileCategory>(
            initialValue: _category,
            items: <DropdownMenuItem<FileCategory>>[
              for (final category in const <FileCategory>[
                FileCategory.custom,
                FileCategory.photos,
                FileCategory.videos,
                FileCategory.documents,
                FileCategory.screenshots,
              ])
                DropdownMenuItem<FileCategory>(
                  value: category,
                  child: Text(category.label),
                ),
            ],
            onChanged: (value) {
              if (value != null) {
                setState(() {
                  _category = value;
                });
              }
            },
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _subpathController,
            decoration: InputDecoration(
              labelText: context.tr('Подпапка-назначение (необязательно)'),
              helperText: context.tr('Например: Incoming или Backup/Phone'),
            ),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(
            _FolderChoice(
              category: _category,
              targetSubpath: _subpathController.text.trim(),
            ),
          ),
          child: const Text('Добавить'),
        ),
      ],
    );
  }
}
