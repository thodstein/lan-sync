/// UI встроенной системы обновлений: баннер на дашборде и раздел в «Устройствах и безопасности».
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/updates/update_service.dart';
import '../providers.dart';
import '../ui_formatters.dart';

/// Подтверждение установки и запуск установщика (APK на Android / PowerShell-обновление на Windows).
Future<void> installUpdateWithConfirmation(
  BuildContext context,
  WidgetRef ref,
) async {
  final services = ref.read(appServicesProvider);
  final update = services.update;
  final latest = update.state.latest;
  if (latest == null || update.state.phase != UpdatePhase.readyToInstall) {
    return;
  }
  final isAndroid = services.isAndroid;
  final unsignedWarning = update.state.manifestSigned
      ? ''
      : '\n\n${context.tr('Внимание: манифест обновления без Ed25519-подписи (legacy-релиз GitHub). Проверяются только HTTPS и SHA-256 файла.')}';
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      icon: const Icon(Icons.system_update_rounded),
      title: Text('Установить обновление v${latest.version}?'),
      content: Text(
        (isAndroid
                ? 'Откроется системный установщик Android. Подтвердите установку — LAN Sync обновится поверх текущей версии. '
                      'Все данные, настройки, Vault, контакты и ключи сохранятся, удалять приложение не нужно.'
                : 'LAN Sync закроется, заменит файлы приложения новой версией и автоматически запустится снова. '
                      'Все данные, настройки, Vault, контакты и ключи сохранятся — переустанавливать приложение не нужно.\n\n'
                      'Обновление работает для portable-сборки в папке с правами на запись (не Program Files).') +
            unsignedWarning,
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          icon: const Icon(Icons.system_update_alt_rounded),
          label: const Text('Установить'),
        ),
      ],
    ),
  );
  if (confirmed != true || !context.mounted) {
    return;
  }
  await update.installDownloaded(
    beforeExit: () async {
      await services.onShutdown();
    },
  );
  if (!context.mounted) {
    return;
  }
  final state = update.state;
  if (state.message != null && !services.isWindows) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(state.message!)));
  }
}

/// Полный цикл автообновления по кнопке: поиск (GitHub + зеркала), загрузка
/// с проверкой SHA-256 и предложение установки. Результат показывается
/// снекбаром, прогресс — через состояние обновления на дашборде/в настройках.
Future<void> runAutoUpdate(BuildContext context, WidgetRef ref) async {
  final update = ref.read(appServicesProvider).update;
  void showMessage(String message) {
    if (!context.mounted) {
      return;
    }
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  if (update.state.isBusy) {
    return;
  }
  final UpdateState state;
  if (update.state.phase == UpdatePhase.readyToInstall) {
    state = update.state;
  } else {
    state = await update.autoUpdate();
  }
  if (!context.mounted) {
    return;
  }
  if (state.phase == UpdatePhase.readyToInstall) {
    await installUpdateWithConfirmation(context, ref);
    return;
  }
  if (state.phase == UpdatePhase.upToDate) {
    showMessage(
      state.message ?? 'Установлена последняя версия: ${AppVersion.display}',
    );
  } else if (state.phase == UpdatePhase.error) {
    showMessage(state.message ?? 'Не удалось обновить приложение');
  } else if (state.phase == UpdatePhase.available) {
    showMessage(state.message ?? 'Доступно обновление');
  }
}

/// Кнопка «Автообновление» для AppBar/NavigationRail: ищет и скачивает
/// обновление, показывает прогресс и индикатор наличия новой версии.
class AutoUpdateIconButton extends ConsumerWidget {
  const AutoUpdateIconButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final services = ref.read(appServicesProvider);
    final state =
        ref.watch(updateStateProvider).asData?.value ?? services.update.state;
    final busy = state.isBusy;
    final hasUpdate = state.hasUpdate;
    return IconButton(
      tooltip: context.tr('Автообновление'),
      onPressed: busy ? null : () => unawaited(runAutoUpdate(context, ref)),
      icon: busy
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Badge(
              isLabelVisible: hasUpdate,
              child: const Icon(Icons.system_update_rounded),
            ),
    );
  }
}

/// Кнопка «Автообновление» для `NavigationRail` Windows: в расширенном режиме
/// показывает подпись, в компактном — иконку с подсказкой.
class AutoUpdateRailButton extends ConsumerWidget {
  const AutoUpdateRailButton({super.key, required this.extended});

  final bool extended;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!extended) {
      return const AutoUpdateIconButton();
    }
    final services = ref.read(appServicesProvider);
    final state =
        ref.watch(updateStateProvider).asData?.value ?? services.update.state;
    final busy = state.isBusy;
    final hasUpdate = state.hasUpdate;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: FilledButton.tonalIcon(
        onPressed: busy ? null : () => unawaited(runAutoUpdate(context, ref)),
        icon: busy
            ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Badge(
                isLabelVisible: hasUpdate,
                child: const Icon(Icons.system_update_rounded, size: 20),
              ),
        label: const Text(
          'Автообновление',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}

/// Компактный баннер «Доступно обновление» на дашборде (появляется после автопроверки).
class UpdateBanner extends ConsumerStatefulWidget {
  const UpdateBanner({super.key});

  @override
  ConsumerState<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends ConsumerState<UpdateBanner> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(ref.read(appServicesProvider).update.maybeAutoCheck());
      }
    });
  }

  Future<void> _download() async {
    final update = ref.read(appServicesProvider).update;
    await update.downloadLatest();
    if (!mounted) {
      return;
    }
    final state = update.state;
    if (state.phase == UpdatePhase.error && state.message != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(state.message!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final asyncState = ref.watch(updateStateProvider);
    final services = ref.read(appServicesProvider);
    final state = asyncState.asData?.value ?? services.update.state;
    if (!state.hasUpdate || state.latest == null) {
      return const SizedBox.shrink();
    }
    final info = state.latest!;
    final asset = state.asset;
    final downloading = state.phase == UpdatePhase.downloading;
    final ready = state.phase == UpdatePhase.readyToInstall;
    final sizeText = asset == null || asset.size <= 0
        ? ''
        : ' (${formatBytes(asset.size)})';
    return Card(
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Icon(
                  Icons.system_update_rounded,
                  color: scheme.onPrimaryContainer,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        'Доступно обновление v${info.version} (сборка ${info.build})',
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        state.message ?? '',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                      if (info.notes.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 6),
                        Text(
                          info.notes,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                      ],
                      const SizedBox(height: 6),
                      if (!state.manifestSigned)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Text(
                            'Внимание: манифест без Ed25519-подписи (legacy) — проверяются только HTTPS и SHA-256.',
                            key: const Key('update-banner-unsigned-warning'),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.error,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      Text(
                        'Данные, настройки, Vault, контакты и ключи сохранятся — переустанавливать и удалять приложение не нужно.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (downloading) ...<Widget>[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(
                  value: state.progress > 0 ? state.progress : null,
                  minHeight: 8,
                  color: scheme.primary,
                  backgroundColor: scheme.surface,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '${(state.progress * 100).clamp(0, 100).round()}% · '
                '${formatBytes(state.receivedBytes)} из ${formatBytes(state.totalBytes)}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onPrimaryContainer,
                ),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 10,
              runSpacing: 8,
              children: <Widget>[
                if (state.phase == UpdatePhase.available)
                  FilledButton.icon(
                    onPressed: _download,
                    icon: const Icon(Icons.download_rounded),
                    label: Text('Скачать обновление$sizeText'),
                  ),
                if (state.phase == UpdatePhase.installing)
                  FilledButton.icon(
                    onPressed: null,
                    icon: const Icon(Icons.hourglass_top_rounded),
                    label: const Text('Подготовка установки…'),
                  ),
                if (ready)
                  FilledButton.icon(
                    onPressed: () =>
                        installUpdateWithConfirmation(context, ref),
                    icon: const Icon(Icons.system_update_alt_rounded),
                    label: const Text('Установить обновление'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Раздел «Обновления приложения» для экрана «Устройства и безопасность».
class UpdateSection extends ConsumerStatefulWidget {
  const UpdateSection({super.key});

  @override
  ConsumerState<UpdateSection> createState() => _UpdateSectionState();
}

class _UpdateSectionState extends ConsumerState<UpdateSection> {
  bool _autoCheck = true;
  bool _autoCheckLoaded = false;
  String _channel = 'stable';
  String _previousVersion = '';
  final TextEditingController _mirrorController = TextEditingController();
  bool _mirrorBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadSettings();
    });
  }

  @override
  void dispose() {
    _mirrorController.dispose();
    super.dispose();
  }

  Future<void> _loadSettings() async {
    final update = ref.read(appServicesProvider).update;
    final enabled = await update.isAutoCheckEnabled();
    final channel = await update.updateChannel();
    final previous = await update.previousVersion();
    final customMirror = await update.customMirrorUrl();
    if (mounted) {
      setState(() {
        _autoCheck = enabled;
        _autoCheckLoaded = true;
        _channel = channel;
        _previousVersion = previous;
        if (_mirrorController.text.isEmpty) {
          _mirrorController.text = customMirror;
        }
      });
    }
    await update.maybeAutoCheck();
  }

  Future<void> _saveMirror() async {
    if (_mirrorBusy) {
      return;
    }
    setState(() => _mirrorBusy = true);
    try {
      final update = ref.read(appServicesProvider).update;
      final ok = await update.setCustomMirrorUrl(_mirrorController.text);
      if (!mounted) {
        return;
      }
      if (ok) {
        _mirrorController.text = await update.customMirrorUrl();
        if (!mounted) {
          return;
        }
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text(
                'Зеркало обновлений сохранено. Используется HTTPS-префикс.',
              ),
            ),
          );
      } else {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text(
                'Укажите корректный HTTPS-адрес зеркала, например https://gh-proxy.com/',
              ),
            ),
          );
      }
    } finally {
      if (mounted) {
        setState(() => _mirrorBusy = false);
      }
    }
  }

  Future<void> _clearMirror() async {
    if (_mirrorBusy) {
      return;
    }
    setState(() => _mirrorBusy = true);
    try {
      final update = ref.read(appServicesProvider).update;
      await update.setCustomMirrorUrl('');
      if (mounted) {
        setState(() => _mirrorController.clear());
      }
    } finally {
      if (mounted) {
        setState(() => _mirrorBusy = false);
      }
    }
  }

  Future<void> _setChannel(String value) async {
    setState(() => _channel = value);
    await ref.read(appServicesProvider).update.setUpdateChannel(value);
  }

  Future<void> _rollback() async {
    final update = ref.read(appServicesProvider).update;
    final state = await update.prepareRollback();
    if (!mounted) {
      return;
    }
    if (state.phase == UpdatePhase.available) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Откат к v${state.latest?.version ?? _previousVersion} готов: нажмите «Скачать», затем «Установить».',
            ),
          ),
        );
    } else if (state.message != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(state.message!)));
    }
  }

  Future<void> _toggleAutoCheck(bool value) async {
    setState(() {
      _autoCheck = value;
    });
    await ref.read(appServicesProvider).update.setAutoCheckEnabled(value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    final update = services.update;
    final asyncState = ref.watch(updateStateProvider);
    final state = asyncState.asData?.value ?? update.state;
    final info = state.latest;
    final asset = state.asset;
    final downloading = state.phase == UpdatePhase.downloading;
    final ready = state.phase == UpdatePhase.readyToInstall;
    final platformLabel = services.isAndroid
        ? 'Android APK (универсальный)'
        : services.isWindows
        ? 'Windows x64 (portable)'
        : 'Платформа не поддерживается';
    final messageColor = state.phase == UpdatePhase.error
        ? scheme.error
        : (state.phase == UpdatePhase.available || ready
              ? scheme.primary
              : scheme.onSurfaceVariant);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 12, 4, 10),
          child: Row(
            children: <Widget>[
              Icon(
                Icons.system_update_rounded,
                size: 20,
                color: scheme.primary,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Обновления приложения',
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const Icon(Icons.info_outline_rounded, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Текущая версия: ${AppVersion.display} · $platformLabel',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Text(
                  'Обновления публикуются в GitHub Releases (thodstein/lan-sync) и устанавливаются поверх текущей версии: '
                  'Android — через системный установщик APK, Windows — автоматической заменой файлов и перезапуском. '
                  'Если GitHub недоступен, автоматически используются проверенные зеркала (gh-proxy.com, gh-proxy.org и др.) '
                  'с обязательной проверкой подписи манифеста Ed25519 и SHA-256 файла. '
                  'База данных, настройки, Vault, контакты, ключи и сопряжения хранятся отдельно от файлов приложения и сохраняются — '
                  'переустанавливать или удалять LAN Sync не нужно.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text(
                    'Проверять обновления автоматически при запуске',
                  ),
                  subtitle: const Text(
                    'Не чаще одного раза в 6 часов; уведомление появится на дашборде.',
                  ),
                  value: _autoCheckLoaded ? _autoCheck : true,
                  onChanged: _autoCheckLoaded ? _toggleAutoCheck : null,
                ),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        const Icon(Icons.swap_vert_rounded, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Канал обновлений:',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 10,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 320),
                          child: DropdownButton<String>(
                            value: _channel,
                            isExpanded: true,
                            items: const <DropdownMenuItem<String>>[
                              DropdownMenuItem<String>(
                                value: 'stable',
                                child: Text(
                                  'Стабильный (stable)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              DropdownMenuItem<String>(
                                value: 'beta',
                                child: Text(
                                  'Бета-канал (beta, пре-релизы)',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                            onChanged: (value) {
                              if (value != null) {
                                _setChannel(value);
                              }
                            },
                          ),
                        ),
                        if (_previousVersion.isNotEmpty)
                          OutlinedButton.icon(
                            onPressed: state.isBusy ? null : _rollback,
                            icon: const Icon(Icons.undo_rounded, size: 18),
                            label: Text('Откатить к v$_previousVersion'),
                          ),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Row(
                  children: <Widget>[
                    const Icon(Icons.dns_outlined, size: 18),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Своё зеркало обновлений (необязательно):',
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                TextField(
                  controller: _mirrorController,
                  keyboardType: TextInputType.url,
                  enabled: !_mirrorBusy,
                  decoration: InputDecoration(
                    hintText: 'https://gh-proxy.com/',
                    prefixIcon: const Icon(Icons.link_rounded),
                    helperText: 'Пусто — авто: GitHub, затем проверенные зеркала и последнее удачное.',
                    helperMaxLines: 3,
                  ),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: <Widget>[
                    FilledButton.tonalIcon(
                      onPressed: _mirrorBusy ? null : _saveMirror,
                      icon: const Icon(Icons.save_outlined, size: 18),
                      label: const Text('Сохранить зеркало'),
                    ),
                    TextButton.icon(
                      onPressed: _mirrorBusy ? null : _clearMirror,
                      icon: const Icon(Icons.restart_alt_rounded, size: 18),
                      label: const Text('Сбросить'),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    FilledButton.icon(
                      onPressed: state.isBusy
                          ? null
                          : () => unawaited(runAutoUpdate(context, ref)),
                      icon: state.isBusy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.system_update_rounded),
                      label: Text(
                        state.phase == UpdatePhase.checking
                            ? 'Поиск обновлений…'
                            : state.phase == UpdatePhase.downloading
                            ? 'Загрузка обновления…'
                            : state.phase == UpdatePhase.installing
                            ? 'Установка…'
                            : 'Автообновление',
                      ),
                    ),
                    OutlinedButton.icon(
                      onPressed: state.isBusy
                          ? null
                          : () => update.checkForUpdates(),
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Проверить обновления'),
                    ),
                    if (state.phase == UpdatePhase.available)
                      FilledButton.tonalIcon(
                        onPressed: () => update.downloadLatest(),
                        icon: const Icon(Icons.download_rounded),
                        label: Text(
                          'Скачать v${info?.version ?? ''}'
                          '${asset != null && asset.size > 0 ? ' (${formatBytes(asset.size)})' : ''}',
                        ),
                      ),
                    if (ready)
                      FilledButton.icon(
                        onPressed: () =>
                            installUpdateWithConfirmation(context, ref),
                        icon: const Icon(Icons.system_update_alt_rounded),
                        label: const Text('Установить обновление'),
                      ),
                    if (state.phase == UpdatePhase.installing)
                      FilledButton.icon(
                        onPressed: null,
                        icon: const Icon(Icons.hourglass_top_rounded),
                        label: const Text('Подготовка установки…'),
                      ),
                    if (state.source != null)
                      Text(
                        '${context.tr('Источник')}: ${state.source}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                    if (state.checkedAt != null)
                      Text(
                        'Проверено: ${formatDateTime(state.checkedAt)}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
                if (downloading) ...<Widget>[
                  const SizedBox(height: 14),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: state.progress > 0 ? state.progress : null,
                      minHeight: 8,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${(state.progress * 100).clamp(0, 100).round()}% · '
                    '${formatBytes(state.receivedBytes)} из ${formatBytes(state.totalBytes)} · проверка SHA-256 после загрузки',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (!state.manifestSigned && state.hasUpdate) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    key: const Key('update-unsigned-warning'),
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.errorContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          Icons.warning_amber_rounded,
                          size: 18,
                          color: scheme.onErrorContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'Манифест обновления без Ed25519-подписи (legacy-релиз GitHub): проверяются только HTTPS и SHA-256 файла. Неподписанный файл Windows без подписи манифеста будет отклонён.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onErrorContainer,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (state.message != null) ...<Widget>[
                  const SizedBox(height: 10),
                  Text(
                    state.message!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: messageColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (info != null &&
                    state.hasUpdate &&
                    info.notes.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      'Что нового в v${info.version}:\n${info.notes}',
                      style: theme.textTheme.bodySmall,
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
