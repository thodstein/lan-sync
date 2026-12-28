/// Студия темы LAN Sync: режим темы, акцент, стиль значков в приложении,
/// плавность анимаций и живой предпросмотр компонентов.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/database/app_database.dart';
import '../providers.dart';
import '../theme.dart';
import 'brand.dart';
import 'expressive.dart';

/// Открывает студию темы.
Future<void> showThemeStudioDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    builder: (_) => const ThemeStudioDialog(),
  );
}

class ThemeStudioDialog extends ConsumerStatefulWidget {
  const ThemeStudioDialog({super.key});

  @override
  ConsumerState<ThemeStudioDialog> createState() => _ThemeStudioDialogState();
}

class _ThemeStudioDialogState extends ConsumerState<ThemeStudioDialog> {
  String _themeMode = 'system';
  String _accent = 'teal';
  String _iconVariant = LanSyncIconVariants.brand;
  bool _motionEnabled = true;
  bool _loaded = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    try {
      final db = ref.read(appServicesProvider).db;
      final themeMode =
          await db.getKv(KvKeys.appThemeMode, defaultValue: 'system') ??
          'system';
      final accent =
          await db.getKv(KvKeys.appAccent, defaultValue: 'teal') ?? 'teal';
      final iconVariant = await db.getKv(
        KvKeys.appIconVariant,
        defaultValue: LanSyncIconVariants.brand,
      );
      final motionRaw = await db.getKv(KvKeys.appMotionEnabled);
      if (!mounted) {
        return;
      }
      setState(() {
        _themeMode =
            const <String>{'system', 'light', 'dark'}.contains(themeMode)
            ? themeMode
            : 'system';
        _accent = lanSyncAccentColors.containsKey(accent) ? accent : 'teal';
        _iconVariant = LanSyncIconVariants.normalize(iconVariant);
        _motionEnabled = motionRaw != 'false';
        _loaded = true;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loaded = true);
      }
    }
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _saveValue(
    String key,
    String value, {
    required VoidCallback apply,
    required VoidCallback rollback,
  }) async {
    setState(apply);
    try {
      await ref.read(appServicesProvider).db.setKv(key, value);
    } catch (error) {
      if (mounted) {
        setState(rollback);
        _snack('Не удалось сохранить настройки темы: $error');
      }
    }
  }

  Future<void> _setThemeMode(String value) {
    final previous = _themeMode;
    return _saveValue(
      KvKeys.appThemeMode,
      value,
      apply: () => _themeMode = value,
      rollback: () => _themeMode = previous,
    );
  }

  Future<void> _setAccent(String value) {
    final previous = _accent;
    return _saveValue(
      KvKeys.appAccent,
      value,
      apply: () => _accent = value,
      rollback: () => _accent = previous,
    );
  }

  Future<void> _setIconVariant(String value) {
    final previous = _iconVariant;
    return _saveValue(
      KvKeys.appIconVariant,
      value,
      apply: () => _iconVariant = value,
      rollback: () => _iconVariant = previous,
    );
  }

  Future<void> _setMotionEnabled(bool value) {
    final previous = _motionEnabled;
    return _saveValue(
      KvKeys.appMotionEnabled,
      value ? 'true' : 'false',
      apply: () => _motionEnabled = value,
      rollback: () => _motionEnabled = previous,
    );
  }

  Future<void> _reset() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final db = ref.read(appServicesProvider).db;
      await db.setKv(KvKeys.appThemeMode, 'system');
      await db.setKv(KvKeys.appAccent, 'teal');
      await db.setKv(KvKeys.appIconVariant, LanSyncIconVariants.brand);
      await db.setKv(KvKeys.appMotionEnabled, 'true');
      if (!mounted) {
        return;
      }
      setState(() {
        _themeMode = 'system';
        _accent = 'teal';
        _iconVariant = LanSyncIconVariants.brand;
        _motionEnabled = true;
      });
      _snack('Оформление сброшено к настройкам по умолчанию.');
    } catch (error) {
      if (mounted) {
        _snack('Не удалось сбросить оформление: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  void _close() {
    if (mounted) {
      Navigator.of(context).maybePop();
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

  String _iconVariantLabel(String key) {
    switch (key) {
      case LanSyncIconVariants.mono:
        return 'Монохромный';
      case LanSyncIconVariants.classic:
        return 'Классический';
      default:
        return 'Фирменный';
    }
  }

  IconData _iconVariantIcon(String key) {
    switch (key) {
      case LanSyncIconVariants.mono:
        return Icons.contrast_rounded;
      case LanSyncIconVariants.classic:
        return Icons.sync_rounded;
      default:
        return Icons.auto_awesome_rounded;
    }
  }

  Widget _sectionTitle(BuildContext context, String text) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 16, bottom: 6),
      child: Semantics(
        header: true,
        child: Text(
          text,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return LanSyncAppearanceScope(
      iconVariant: _iconVariant,
      motionEnabled: _motionEnabled,
      child: Semantics(
        container: true,
        label: context.tr('Предпросмотр оформления'),
        child: ExcludeSemantics(
          child: IgnorePointer(
            child: ExpressiveSurface(
              padding: const EdgeInsets.all(16),
              radius: 18,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(
                    children: <Widget>[
                      const LanSyncBrandMark(size: 42),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'LAN Sync',
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            Text(
                              'Так выглядит интерфейс с выбранным оформлением',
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
                  const TextField(
                    decoration: InputDecoration(
                      labelText: 'Поле ввода',
                      hintText: 'Подсказка',
                      prefixIcon: Icon(Icons.edit_outlined),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      FilledButton(
                        onPressed: () {},
                        child: const Text('Кнопка'),
                      ),
                      OutlinedButton(
                        onPressed: () {},
                        child: const Text('Отмена'),
                      ),
                      const Chip(
                        avatar: Icon(Icons.verified_user_rounded, size: 16),
                        label: Text('Защищено'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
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
    final maxHeight = (size.height - (narrow ? 16 : 56)).clamp(280.0, 880.0);
    final systemReduceMotion =
        MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final compactHeader =
        narrow || MediaQuery.textScalerOf(context).scale(1) > 1.3;

    final headerIcon = ExcludeSemantics(
      child: Container(
        width: 40,
        height: 40,
        decoration: BoxDecoration(
          color: scheme.primaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(
          Icons.palette_outlined,
          color: scheme.onPrimaryContainer,
          size: 22,
        ),
      ),
    );
    final closeButton = IconButton(
      tooltip: context.tr('Закрыть'),
      onPressed: _close,
      icon: const Icon(Icons.close_rounded),
    );
    final headerTitle = Semantics(
      header: true,
      child: Text(
        'Студия темы и значков',
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final headerSubtitle = Text(
      'Тема, акцент, стиль значков и анимации применяются сразу.',
      style: theme.textTheme.bodySmall?.copyWith(
        color: scheme.onSurfaceVariant,
      ),
    );
    final header = compactHeader
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[headerIcon, const Spacer(), closeButton],
                ),
                const SizedBox(height: 2),
                headerTitle,
                const SizedBox(height: 2),
                headerSubtitle,
              ],
            ),
          )
        : Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 8, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                headerIcon,
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      headerTitle,
                      const SizedBox(height: 2),
                      headerSubtitle,
                    ],
                  ),
                ),
                closeButton,
              ],
            ),
          );

    return Dialog(
      key: const ValueKey<String>('theme-studio-dialog'),
      insetPadding: EdgeInsets.symmetric(
        horizontal: narrow ? 6 : 20,
        vertical: narrow ? 8 : 28,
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
              header,
              const Divider(height: 1),
              Flexible(
                child: SingleChildScrollView(
                  key: const ValueKey<String>('theme-studio-scroll'),
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
                  child: _loaded
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: <Widget>[
                            _sectionTitle(context, 'Тема оформления'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: <Widget>[
                                for (final entry
                                    in const <(String, String, IconData)>[
                                      (
                                        'system',
                                        'Системная',
                                        Icons.brightness_auto_rounded,
                                      ),
                                      (
                                        'light',
                                        'Светлая',
                                        Icons.light_mode_outlined,
                                      ),
                                      (
                                        'dark',
                                        'Тёмная',
                                        Icons.dark_mode_outlined,
                                      ),
                                    ])
                                  ChoiceChip(
                                    key: ValueKey<String>(
                                      'theme-studio-mode-${entry.$1}',
                                    ),
                                    avatar: Icon(entry.$3, size: 18),
                                    label: Text(entry.$2),
                                    selected: _themeMode == entry.$1,
                                    onSelected: (_) =>
                                        unawaited(_setThemeMode(entry.$1)),
                                  ),
                              ],
                            ),
                            _sectionTitle(context, 'Акцентный цвет'),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: <Widget>[
                                for (final entry in lanSyncAccentColors.entries)
                                  ChoiceChip(
                                    key: ValueKey<String>(
                                      'theme-studio-accent-${entry.key}',
                                    ),
                                    avatar: CircleAvatar(
                                      backgroundColor: entry.value,
                                      radius: 8,
                                    ),
                                    label: Text(_accentLabel(entry.key)),
                                    selected: _accent == entry.key,
                                    onSelected: (_) =>
                                        unawaited(_setAccent(entry.key)),
                                  ),
                              ],
                            ),
                            _sectionTitle(
                              context,
                              'Стиль значков в приложении',
                            ),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: <Widget>[
                                for (final variant
                                    in LanSyncIconVariants.values)
                                  ChoiceChip(
                                    key: ValueKey<String>(
                                      'theme-studio-icon-$variant',
                                    ),
                                    avatar: Icon(
                                      _iconVariantIcon(variant),
                                      size: 18,
                                    ),
                                    label: Text(_iconVariantLabel(variant)),
                                    selected: _iconVariant == variant,
                                    onSelected: (_) =>
                                        unawaited(_setIconVariant(variant)),
                                  ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              'Меняет логотип и значки навигации внутри приложения. Значок на домашнем экране Android задаётся системой и не меняется.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 8),
                            SwitchListTile(
                              contentPadding: EdgeInsets.zero,
                              key: const ValueKey<String>(
                                'theme-studio-motion',
                              ),
                              secondary: Icon(
                                _motionEnabled
                                    ? Icons.animation_rounded
                                    : Icons.motion_photos_off_outlined,
                                color: scheme.onSurfaceVariant,
                              ),
                              title: const Text('Плавные анимации'),
                              subtitle: const Text(
                                'Переходы экранов и диалогов. При выключении интерфейс реагирует мгновенно.',
                              ),
                              value: _motionEnabled,
                              onChanged: (value) =>
                                  unawaited(_setMotionEnabled(value)),
                            ),
                            if (systemReduceMotion) ...<Widget>[
                              const SizedBox(height: 4),
                              Text(
                                'Система просит уменьшить движение — анимации отключены.',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                            _sectionTitle(context, 'Предпросмотр оформления'),
                            _buildPreview(context),
                            const SizedBox(height: 10),
                            Text(
                              'Изменения применяются сразу и сохраняются в настройках устройства.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        )
                      : const Padding(
                          padding: EdgeInsets.all(28),
                          child: Center(
                            child: SizedBox(
                              width: 28,
                              height: 28,
                              child: CircularProgressIndicator(strokeWidth: 3),
                            ),
                          ),
                        ),
                ),
              ),
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 14),
                child: OverflowBar(
                  alignment: MainAxisAlignment.end,
                  spacing: 8,
                  overflowSpacing: 8,
                  children: <Widget>[
                    OutlinedButton(
                      key: const ValueKey<String>('theme-studio-reset'),
                      style: OutlinedButton.styleFrom(
                        minimumSize: const Size(64, 48),
                      ),
                      onPressed: _busy || !_loaded ? null : _reset,
                      child: const Text('Сбросить'),
                    ),
                    FilledButton(
                      key: const ValueKey<String>('theme-studio-done'),
                      style: FilledButton.styleFrom(
                        minimumSize: const Size(64, 48),
                      ),
                      onPressed: _close,
                      child: const Text('Готово'),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
