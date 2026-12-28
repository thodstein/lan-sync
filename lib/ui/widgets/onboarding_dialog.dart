/// Мастер первого запуска LAN Sync 2.0 (5 шагов): язык и оформление,
/// профиль и папки, сопряжение, резервные копии и итоговый чек-лист.
library;

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../core/utils/native_bridge.dart';
import '../../l10n/l10n.dart';
import '../providers.dart';
import '../theme.dart';
import 'expressive.dart';
import 'onboarding_controller.dart';

/// Необязательный хук выбора каталога (упрощает widget-тесты).
typedef OnboardingDirectoryPicker = Future<String?> Function();

class OnboardingDialog extends ConsumerStatefulWidget {
  const OnboardingDialog({super.key, this.pickDirectory});

  /// Выбор корневой папки; по умолчанию — нативный Android SAF или
  /// `file_picker` на Windows/desktop.
  final OnboardingDirectoryPicker? pickDirectory;

  @override
  ConsumerState<OnboardingDialog> createState() => _OnboardingDialogState();
}

class _OnboardingDialogState extends ConsumerState<OnboardingDialog> {
  final TextEditingController _rootController = TextEditingController();
  OnboardingController? _controller;
  bool _loading = true;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadDraft());
  }

  @override
  void dispose() {
    _rootController.dispose();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _loadDraft() async {
    OnboardingController controller;
    try {
      final services = ref.read(appServicesProvider);
      final db = services.db;
      final language =
          await db.getKv(
            KvKeys.appLanguage,
            defaultValue: AppLanguage.system,
          ) ??
          AppLanguage.system;
      final themeMode =
          await db.getKv(KvKeys.appThemeMode, defaultValue: 'system') ??
          'system';
      final accent =
          await db.getKv(KvKeys.appAccent, defaultValue: 'teal') ?? 'teal';
      final iconVariant =
          await db.getKv(KvKeys.appIconVariant, defaultValue: 'brand') ??
          'brand';
      final motionRaw = await db.getKv(KvKeys.appMotionEnabled);
      final rootFolder =
          await db.getKv(KvKeys.rootFolderPath, defaultValue: '') ?? '';
      final reminderRaw = await db.getKv(KvKeys.backupReminderEnabled);
      final scheduleRaw = await db.getKv(KvKeys.backupScheduleEnabled);
      final settings = await db.getSettings();

      OnboardingDraft base;
      final rawProfile = await db.getKv(KvKeys.onboardingProfile);
      if (rawProfile != null && rawProfile.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawProfile);
          base = decoded is Map
              ? OnboardingDraft.fromJson(Map<String, dynamic>.from(decoded))
              : OnboardingDraft();
        } catch (_) {
          base = OnboardingDraft();
        }
      } else {
        base = OnboardingDraft();
      }

      // Текущие значения из KV/настроек приоритетнее старого профиля.
      base
        ..language = AppLanguage.values.contains(language)
            ? language
            : AppLanguage.system
        ..themeMode =
            const <String>{'system', 'light', 'dark'}.contains(themeMode)
            ? themeMode
            : 'system'
        ..accent = lanSyncAccentColors.containsKey(accent) ? accent : 'teal'
        ..iconVariant = LanSyncIconVariants.normalize(iconVariant)
        ..motionEnabled = motionRaw != 'false'
        ..rootFolderPath = rootFolder
        ..bandwidthLimitMbPerSec = settings.bandwidthLimitMbPerSec < 0
            ? 0
            : settings.bandwidthLimitMbPerSec
        ..batteryThreshold = settings.batteryThreshold.clamp(0, 100)
        ..videoOnlyWhileCharging = settings.syncVideoOnlyWhileCharging
        ..backupReminderEnabled = reminderRaw != 'false'
        ..backupScheduleEnabled = scheduleRaw == 'true';

      final rawCategories = await db.getKv(KvKeys.enabledCategories);
      if (rawCategories != null && rawCategories.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawCategories);
          if (decoded is List) {
            final categories = decoded
                .map((item) => '$item')
                .where((item) => item.trim().isNotEmpty)
                .toSet();
            if (categories.isNotEmpty) {
              base.categories = categories;
            }
          }
        } catch (_) {
          // Повреждённое значение — оставляем категории профиля.
        }
      }

      controller = OnboardingController(draft: base);
      _rootController.text = base.rootFolderPath;
    } catch (_) {
      controller = OnboardingController();
    }
    if (!mounted) {
      controller.dispose();
      return;
    }
    setState(() {
      _controller = controller;
      _loading = false;
    });
  }

  void _showSnack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Применяет оформление сразу (язык/тема/акцент), чтобы фон и подписи
  /// обновлялись без ожидания завершения мастера.
  Future<void> _saveAppearanceLive() async {
    final controller = _controller;
    if (controller == null) {
      return;
    }
    try {
      final db = ref.read(appServicesProvider).db;
      await db.setKv(KvKeys.appLanguage, controller.draft.language);
      await db.setKv(KvKeys.appThemeMode, controller.draft.themeMode);
      await db.setKv(KvKeys.appAccent, controller.draft.accent);
    } catch (_) {
      // Ошибка предпросмотра не должна прерывать мастер.
    }
  }

  Future<void> _persist({required bool completed}) async {
    final controller = _controller!;
    final draft = controller.draft;
    final services = ref.read(appServicesProvider);
    final db = services.db;
    final rootPath = draft.rootFolderPath.trim();
    final categories =
        draft.categories.where((item) => item.isNotEmpty).toList()..sort();

    await db.setKv(KvKeys.appLanguage, draft.language);
    await db.setKv(KvKeys.appThemeMode, draft.themeMode);
    await db.setKv(KvKeys.appAccent, draft.accent);
    await db.setKv(KvKeys.appIconVariant, draft.iconVariant);
    await db.setKv(
      KvKeys.appMotionEnabled,
      draft.motionEnabled ? 'true' : 'false',
    );
    await db.setKv(KvKeys.rootFolderPath, rootPath);
    await db.setKv(KvKeys.enabledCategories, jsonEncode(categories));
    await db.setKv(
      KvKeys.backupReminderEnabled,
      draft.backupReminderEnabled ? 'true' : 'false',
    );
    await db.setKv(
      KvKeys.backupScheduleEnabled,
      draft.backupScheduleEnabled ? 'true' : 'false',
    );
    // Для расписания сохраняем безопасные значения по умолчанию (ежедневно,
    // 03:00), не перетирая уже настроенные пользователем.
    final existingMask = await db.getKv(KvKeys.backupScheduleDaysMask);
    if (existingMask == null || existingMask.trim().isEmpty) {
      await db.setKv(KvKeys.backupScheduleDaysMask, '127');
    }
    final existingMinute = await db.getKv(KvKeys.backupScheduleMinuteOfDay);
    if (existingMinute == null || existingMinute.trim().isEmpty) {
      await db.setKv(KvKeys.backupScheduleMinuteOfDay, '180');
    }

    await db.updateSettings(
      AppSettingsCompanion(
        batteryThreshold: Value(draft.batteryThreshold.clamp(0, 100)),
        bandwidthLimitMbPerSec: Value(
          draft.bandwidthLimitMbPerSec < 0 ? 0 : draft.bandwidthLimitMbPerSec,
        ),
        syncVideoOnlyWhileCharging: Value(draft.videoOnlyWhileCharging),
      ),
    );

    // Категории файлов из мастера синхронизируются с правилами категорий
    // (направление/удаления существующих правил сохраняются, новые создаются
    // безопасными: двусторонние, удаления выключены). Vault-категории не
    // затрагиваются.
    try {
      for (final category in FileCategory.values) {
        if (!category.isFileCategory) {
          continue;
        }
        await db.setCategoryRule(
          category,
          enabled: draft.categories.isEmpty
              ? true
              : draft.categories.contains(category.name),
        );
      }
    } catch (_) {
      // Правила категорий можно настроить позже в «Категории и папки».
    }

    await db.setKv(
      KvKeys.onboardingProfile,
      draft.encode(completed: completed),
    );
    await db.setKv(KvKeys.onboardingVersion, '${OnboardingController.version}');
    await db.setKv(KvKeys.onboardingSeen, 'true');
    try {
      await services.engine.reloadSettings();
    } catch (_) {
      // Движок перечитает настройки при следующем запуске синхронизации.
    }
  }

  Future<void> _finish({bool skipped = false, bool openDevices = false}) async {
    if (_busy) {
      return;
    }
    final controller = _controller;
    if (controller == null) {
      return;
    }
    final tabs = ref.read(selectedTabProvider.notifier);
    final focus = ref.read(settingsFocusProvider.notifier);
    setState(() => _busy = true);
    try {
      await _persist(completed: !skipped);
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        _showSnack('Не удалось сохранить настройки мастера: $error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop();
    if (openDevices) {
      focus.focus('pairing');
      tabs.select(4);
    }
  }

  String _defaultDirectoryPath(Uri directory) {
    if (directory.scheme == 'file') {
      return directory.toFilePath();
    }
    return Uri.decodeComponent(directory.path);
  }

  Future<String?> _pickDirectoryDefault() async {
    if (NativeBridge.isAndroid) {
      return NativeBridge.pickDirectory();
    }
    final directory = await FilePicker.pickDirectory();
    if (directory == null) {
      return null;
    }
    return _defaultDirectoryPath(directory);
  }

  Future<void> _pickRootFolder() async {
    if (_busy) {
      return;
    }
    try {
      final picker = widget.pickDirectory ?? _pickDirectoryDefault;
      final path = await picker();
      if (path == null || path.trim().isEmpty || !mounted) {
        return;
      }
      final normalized = path.trim();
      _controller?.setRootFolderPath(normalized);
      _rootController.text = normalized;
    } catch (error) {
      if (mounted) {
        _showSnack(
          'Не удалось открыть выбор папки — введите путь вручную: $error',
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Подписи и шаги
  // ---------------------------------------------------------------------------

  String _stepCounter(int step) {
    switch (step) {
      case 0:
        return 'Шаг 1 из 5';
      case 1:
        return 'Шаг 2 из 5';
      case 2:
        return 'Шаг 3 из 5';
      case 3:
        return 'Шаг 4 из 5';
      default:
        return 'Шаг 5 из 5';
    }
  }

  String _stepTitle(int step) {
    switch (step) {
      case 0:
        return 'Язык и оформление';
      case 1:
        return 'Профиль и папки';
      case 2:
        return 'Сопряжение устройств';
      case 3:
        return 'Резервные копии';
      default:
        return 'Всё готово';
    }
  }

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

  String _profileLabel(String profile) {
    switch (profile) {
      case OnboardingProfiles.work:
        return 'Работа';
      case OnboardingProfiles.media:
        return 'Медиа и фото';
      default:
        return 'Личное';
    }
  }

  String _categoryLabel(FileCategory category) {
    switch (category) {
      case FileCategory.photos:
        return 'Фото';
      case FileCategory.screenshots:
        return 'Скриншоты';
      case FileCategory.videos:
        return 'Видео';
      case FileCategory.documents:
        return 'Документы';
      case FileCategory.custom:
        return 'Произвольные папки';
      case FileCategory.contacts:
        return 'Контакты';
      case FileCategory.passwords:
        return 'Пароли';
    }
  }

  String _bandwidthLabel(int value) {
    switch (value) {
      case 2:
        return '2 МБ/с';
      case 10:
        return '10 МБ/с';
      case 50:
        return '50 МБ/с';
      default:
        return 'Без ограничения';
    }
  }

  // ---------------------------------------------------------------------------
  // Содержимое шагов
  // ---------------------------------------------------------------------------

  Widget _stepperHeader(BuildContext context, OnboardingController controller) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final compact =
        MediaQuery.sizeOf(context).width < 420 ||
        MediaQuery.textScalerOf(context).scale(1) > 1.3;
    final closeButton = IconButton(
      tooltip: context.tr('Закрыть'),
      onPressed: _busy ? null : () => unawaited(_finish(skipped: true)),
      icon: const Icon(Icons.close_rounded),
    );
    if (compact) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                const LanSyncBrandMark(size: 40),
                const Spacer(),
                closeButton,
              ],
            ),
            const SizedBox(height: 2),
            Semantics(
              header: true,
              child: Text(
                'Мастер настройки LAN Sync',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              _stepCounter(controller.step),
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurfaceVariant,
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              _stepTitle(controller.step),
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 18, 12, 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const LanSyncBrandMark(size: 46),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Semantics(
                  header: true,
                  child: Text(
                    'Мастер настройки LAN Sync',
                    style: theme.textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _stepCounter(controller.step),
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: scheme.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _stepTitle(controller.step),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
          closeButton,
        ],
      ),
    );
  }

  Widget _stepLead(BuildContext context, String title, String subtitle) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            title,
            style: theme.textTheme.titleLarge?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(BuildContext context, String label) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 12, bottom: 6),
      child: Text(
        label,
        style: theme.textTheme.titleSmall?.copyWith(
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildLanguageThemeStep(
    BuildContext context,
    OnboardingController controller,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _stepLead(
          context,
          'Язык и оформление',
          'Выберите язык интерфейса, тему и акцентный цвет — всё можно изменить позже в настройках.',
        ),
        _sectionLabel(context, 'Язык интерфейса'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final value in AppLanguage.values)
              ChoiceChip(
                key: ValueKey<String>('onboarding-language-$value'),
                label: Text(AppLanguage.label(value)),
                selected: controller.draft.language == value,
                onSelected: (_) {
                  controller.setLanguage(value);
                  unawaited(_saveAppearanceLive());
                },
              ),
          ],
        ),
        _sectionLabel(context, 'Тема оформления'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final entry in const <(String, String, IconData)>[
              ('system', 'Системная', Icons.brightness_auto_rounded),
              ('light', 'Светлая', Icons.light_mode_outlined),
              ('dark', 'Тёмная', Icons.dark_mode_outlined),
            ])
              ChoiceChip(
                key: ValueKey<String>('onboarding-theme-${entry.$1}'),
                avatar: Icon(entry.$3, size: 18),
                label: Text(entry.$2),
                selected: controller.draft.themeMode == entry.$1,
                onSelected: (_) {
                  controller.setThemeMode(entry.$1);
                  unawaited(_saveAppearanceLive());
                },
              ),
          ],
        ),
        _sectionLabel(context, 'Акцентный цвет'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final entry in lanSyncAccentColors.entries)
              ChoiceChip(
                key: ValueKey<String>('onboarding-accent-${entry.key}'),
                avatar: CircleAvatar(backgroundColor: entry.value, radius: 8),
                label: Text(_accentLabel(entry.key)),
                selected: controller.draft.accent == entry.key,
                onSelected: (_) {
                  controller.setAccent(entry.key);
                  unawaited(_saveAppearanceLive());
                },
              ),
          ],
        ),
        const SizedBox(height: 14),
        ExpressiveSurface(
          padding: const EdgeInsets.all(14),
          radius: 16,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Icon(Icons.info_outline_rounded, color: scheme.primary, size: 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Подсказка: тему, акцент, стиль значков и плавность анимаций можно настроить в студии темы.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildProfileFoldersStep(
    BuildContext context,
    OnboardingController controller,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final fileCategories = FileCategory.values
        .where((category) => category.isFileCategory)
        .toList(growable: false);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _stepLead(
          context,
          'Профиль и папки',
          'Отметьте, что синхронизировать, и задайте безопасные ограничения. Удаления по умолчанию выключены, направление — двустороннее.',
        ),
        _sectionLabel(context, 'Профиль использования'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final profile in OnboardingProfiles.values)
              ChoiceChip(
                key: ValueKey<String>('onboarding-profile-$profile'),
                label: Text(_profileLabel(profile)),
                selected: controller.draft.usageProfile == profile,
                onSelected: (_) => controller.applyProfile(profile),
              ),
          ],
        ),
        _sectionLabel(context, 'Категории синхронизации'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final category in fileCategories)
              FilterChip(
                key: ValueKey<String>('onboarding-category-${category.name}'),
                label: Text(_categoryLabel(category)),
                selected: controller.isCategoryEnabled(category.name),
                onSelected: (selected) =>
                    controller.setCategoryEnabled(category.name, selected),
              ),
          ],
        ),
        _sectionLabel(context, 'Корневая папка синхронизации'),
        TextField(
          key: const ValueKey<String>('onboarding-root-folder'),
          controller: _rootController,
          onChanged: controller.setRootFolderPath,
          decoration: InputDecoration(
            labelText: context.tr('Путь к папке (необязательно)'),
            hintText: 'D:\\Sync',
            prefixIcon: const Icon(Icons.folder_outlined),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton.icon(
            key: const ValueKey<String>('onboarding-pick-folder'),
            onPressed: _busy ? null : () => unawaited(_pickRootFolder()),
            icon: const Icon(Icons.folder_open_rounded),
            label: const Text('Выбрать папку…'),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          'Если выбор папки недоступен на устройстве, введите путь вручную в поле выше.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        _sectionLabel(context, 'Лимит скорости'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final value in OnboardingController.bandwidthOptions)
              ChoiceChip(
                key: ValueKey<String>('onboarding-bandwidth-$value'),
                label: Text(_bandwidthLabel(value)),
                selected: controller.draft.bandwidthLimitMbPerSec == value,
                onSelected: (_) => controller.setBandwidthLimit(value),
              ),
          ],
        ),
        _sectionLabel(context, 'Порог батареи'),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: <Widget>[
            for (final value in OnboardingController.batteryThresholdOptions)
              ChoiceChip(
                key: ValueKey<String>('onboarding-battery-$value'),
                label: Text('$value%'),
                selected: controller.draft.batteryThreshold == value,
                onSelected: (_) => controller.setBatteryThreshold(value),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          'Синхронизация приостанавливается, когда заряд батареи ниже порога.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          key: const ValueKey<String>('onboarding-video-charging'),
          title: const Text('Видео только при зарядке'),
          subtitle: const Text(
            'Экономит трафик и батарею: видео синхронизируются только от сети питания.',
          ),
          value: controller.draft.videoOnlyWhileCharging,
          onChanged: controller.setVideoOnlyWhileCharging,
        ),
      ],
    );
  }

  Widget _buildPairingStep(
    BuildContext context,
    OnboardingController controller,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _stepLead(
          context,
          'Сопряжение устройств',
          'Соедините ПК и смартфон по QR-коду или 6-значному коду — ключи E2EE сохранятся на обоих устройствах.',
        ),
        ExpressiveSurface(
          padding: const EdgeInsets.all(16),
          radius: 18,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  ExcludeSemantics(
                    child: Icon(
                      Icons.qr_code_2_rounded,
                      size: 34,
                      color: scheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'На ПК откройте «Устройства и безопасность» → «Создать QR-код и 6-значный код», затем на Android отсканируйте QR или введите код.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text(
                'На Windows при первом запуске один раз разрешите LAN Sync в брандмауэре (scripts\\setup_windows_firewall.ps1 от имени администратора).',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const ValueKey<String>('onboarding-open-devices'),
                  onPressed: _busy
                      ? null
                      : () => unawaited(_finish(openDevices: true)),
                  icon: const Icon(Icons.devices_rounded),
                  label: const Text('Открыть Устройства и безопасность'),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Text(
          'Сопряжение можно выполнить позже: мастер сохранит настройки, а вкладка «Устройства и безопасность» всегда доступна из навигации.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildBackupStep(
    BuildContext context,
    OnboardingController controller,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _stepLead(
          context,
          'Резервные копии',
          'Правило 3-2-1: три копии данных, два разных носителя и одна копия вне дома. Резервные копии шифруются парольной фразой.',
        ),
        ExpressiveSurface(
          padding: const EdgeInsets.all(14),
          radius: 16,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ExcludeSemantics(
                child: Icon(
                  Icons.security_rounded,
                  color: scheme.primary,
                  size: 22,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Парольная фраза не хранится в приложении и не передаётся в облако: без неё восстановить копию невозможно. Создать копию можно в «Настройки → Резервные копии 3-2-1» после задания парольной фразы.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.4,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          key: const ValueKey<String>('onboarding-backup-reminder'),
          title: const Text('Напоминать о резервной копии'),
          subtitle: const Text(
            'Ненавязчивое напоминание раз в неделю, если копия давно не создавалась.',
          ),
          value: controller.draft.backupReminderEnabled,
          onChanged: controller.setBackupReminderEnabled,
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          key: const ValueKey<String>('onboarding-backup-schedule'),
          title: const Text('Расписание резервного копирования'),
          subtitle: const Text(
            'Ежедневно в 03:00 по расписанию. Копия запускается только при сохранённой парольной фразе.',
          ),
          value: controller.draft.backupScheduleEnabled,
          onChanged: controller.setBackupScheduleEnabled,
        ),
      ],
    );
  }

  Widget _summaryRow(BuildContext context, String label, String value) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 150,
            child: Text(
              label,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDoneStep(BuildContext context, OnboardingController controller) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final draft = controller.draft;
    final categories = FileCategory.values
        .where(
          (category) =>
              category.isFileCategory &&
              (draft.categories.isEmpty ||
                  draft.categories.contains(category.name)),
        )
        .map(_categoryLabel)
        .join(', ');
    final rootLabel = draft.rootFolderPath.trim().isEmpty
        ? 'Не выбрана'
        : draft.rootFolderPath.trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _stepLead(
          context,
          'Всё готово',
          'Проверьте выбранные параметры и завершите настройку. Всё можно изменить в любой момент.',
        ),
        ExpressiveSurface(
          padding: const EdgeInsets.all(14),
          radius: 16,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              _summaryRow(context, 'Язык', AppLanguage.label(draft.language)),
              _summaryRow(
                context,
                'Тема',
                draft.themeMode == 'light'
                    ? 'Светлая'
                    : draft.themeMode == 'dark'
                    ? 'Тёмная'
                    : 'Системная',
              ),
              _summaryRow(context, 'Акцент', _accentLabel(draft.accent)),
              _summaryRow(
                context,
                'Профиль',
                _profileLabel(draft.usageProfile),
              ),
              _summaryRow(context, 'Категории', categories),
              _summaryRow(context, 'Корневая папка', rootLabel),
              _summaryRow(
                context,
                'Лимит скорости',
                _bandwidthLabel(draft.bandwidthLimitMbPerSec),
              ),
              _summaryRow(
                context,
                'Порог батареи',
                '${draft.batteryThreshold}%',
              ),
              _summaryRow(
                context,
                'Напоминание о копии',
                draft.backupReminderEnabled ? 'Включено' : 'Выключено',
              ),
              _summaryRow(
                context,
                'Расписание копий',
                draft.backupScheduleEnabled ? 'Включено' : 'Выключено',
              ),
            ],
          ),
        ),
        _sectionLabel(context, 'Чек-лист безопасности'),
        for (final item in const <(IconData, String)>[
          (
            Icons.lock_rounded,
            'E2EE-шифрование трафика: X25519 + Ed25519 + AES-256-GCM',
          ),
          (
            Icons.fingerprint_rounded,
            'Экран блокировки и вход по PIN или биометрии',
          ),
          (
            Icons.key_rounded,
            'Recovery Key для восстановления Vault — храните отдельно',
          ),
          (
            Icons.backup_outlined,
            'Резервные копии 3-2-1 с парольной фразой, которая не хранится в приложении',
          ),
        ])
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                ExcludeSemantics(
                  child: Icon(item.$1, size: 18, color: scheme.primary),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    item.$2,
                    style: theme.textTheme.bodySmall?.copyWith(height: 1.4),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 6),
        Text(
          'Все данные и настройки сохраняются при обновлениях приложения — переустанавливать его не нужно.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  Widget _buildStep(BuildContext context, OnboardingController controller) {
    switch (controller.step) {
      case 0:
        return _buildLanguageThemeStep(context, controller);
      case 1:
        return _buildProfileFoldersStep(context, controller);
      case 2:
        return _buildPairingStep(context, controller);
      case 3:
        return _buildBackupStep(context, controller);
      default:
        return _buildDoneStep(context, controller);
    }
  }

  Widget _footer(BuildContext context, OnboardingController controller) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
      child: OverflowBar(
        alignment: MainAxisAlignment.end,
        spacing: 8,
        overflowSpacing: 8,
        children: <Widget>[
          if (!controller.isLast)
            TextButton(
              key: const ValueKey<String>('onboarding-skip'),
              style: TextButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: _busy ? null : () => unawaited(_finish(skipped: true)),
              child: const Text('Пропустить'),
            ),
          if (controller.canGoBack)
            OutlinedButton.icon(
              key: const ValueKey<String>('onboarding-back'),
              style: OutlinedButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: _busy ? null : controller.back,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('Назад'),
            ),
          if (!controller.isLast)
            FilledButton.icon(
              key: const ValueKey<String>('onboarding-next'),
              style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: _busy ? null : controller.next,
              icon: const Icon(Icons.arrow_forward_rounded, size: 18),
              label: const Text('Далее'),
            )
          else
            FilledButton.icon(
              key: const ValueKey<String>('onboarding-finish'),
              style: FilledButton.styleFrom(minimumSize: const Size(64, 48)),
              onPressed: _busy ? null : () => unawaited(_finish()),
              icon: const Icon(Icons.check_rounded, size: 18),
              label: const Text('Начать пользоваться'),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    if (_loading || controller == null) {
      return Dialog(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Semantics(
            label: context.tr('Загрузка мастера настройки'),
            child: const Center(
              child: SizedBox(
                width: 32,
                height: 32,
                child: CircularProgressIndicator(strokeWidth: 3),
              ),
            ),
          ),
        ),
      );
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final size = MediaQuery.sizeOf(context);
    final narrow = size.width < 420;
    final maxHeight = (size.height - (narrow ? 16 : 48)).clamp(280.0, 900.0);
    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        return Dialog(
          key: const ValueKey<String>('onboarding-dialog'),
          insetPadding: EdgeInsets.symmetric(
            horizontal: narrow ? 6 : 20,
            vertical: narrow ? 8 : 24,
          ),
          backgroundColor: scheme.surfaceContainerHigh,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(20)),
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: 640, maxHeight: maxHeight),
            child: FocusTraversalGroup(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  _stepperHeader(context, controller),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 20),
                    child: Semantics(
                      label: context.tr('Прогресс мастера'),
                      value: _stepCounter(controller.step),
                      child: ExcludeSemantics(
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: controller.progress,
                            minHeight: 6,
                          ),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  const Divider(height: 1),
                  Flexible(
                    child: SingleChildScrollView(
                      key: const ValueKey<String>('onboarding-scroll'),
                      padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
                      child: _buildStep(context, controller),
                    ),
                  ),
                  const Divider(height: 1),
                  _footer(context, controller),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
