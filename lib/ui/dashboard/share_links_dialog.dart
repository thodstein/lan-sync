/// Диалог управления временными ссылками на файлы из индекса синхронизации:
/// список активных ссылок, копирование, отзыв, создание новой ссылки с
/// выбором файла, срока действия и лимита скачиваний, а также QR-код и URL
/// после создания.
library;

import 'dart:async';

import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:qr_flutter/qr_flutter.dart';

import '../../core/database/app_database.dart';
import '../../core/models/enums.dart';
import '../../network/web/web_access_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../widgets/skeleton.dart';

class ShareLinksDialog extends ConsumerStatefulWidget {
  const ShareLinksDialog({super.key});

  @override
  ConsumerState<ShareLinksDialog> createState() => _ShareLinksDialogState();
}

class _ShareLinksDialogState extends ConsumerState<ShareLinksDialog> {
  List<ShareLinkView> _links = const <ShareLinkView>[];
  bool _loading = true;
  bool _mutating = false;
  bool _includeInactive = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_load());
    });
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _load() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final views = await ref
          .read(appServicesProvider)
          .webAccess
          .listShareLinks(includeInactive: _includeInactive);
      if (!mounted) {
        return;
      }
      setState(() {
        _links = views;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = '$error';
        _loading = false;
      });
    }
  }

  void _setIncludeInactive(bool value) {
    if (_loading || value == _includeInactive) {
      return;
    }
    setState(() => _includeInactive = value);
    unawaited(_load());
  }

  Future<void> _openQr(ShareLinkView view) async {
    final url = view.urls.isNotEmpty ? view.urls.first : '';
    if (url.isEmpty) {
      _snack('Ссылка неактивна — QR-код недоступен');
      return;
    }
    final link = view.link;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final scheme = theme.colorScheme;
        final screen = MediaQuery.sizeOf(dialogContext);
        final width = (screen.width - 112).clamp(220.0, 400.0);
        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 16,
          ),
          icon: Icon(Icons.qr_code_2_rounded, color: scheme.primary),
          title: const Text('QR-код ссылки'),
          content: SizedBox(
            width: width,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    link.fileName,
                    textAlign: TextAlign.center,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 12),
                  Semantics(
                    label: context.tr('QR-код для открытия ссылки'),
                    image: true,
                    child: Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: QrImageView(
                        data: url,
                        version: QrVersions.auto,
                        size: 180,
                        backgroundColor: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: SelectableText(
                      url,
                      textAlign: TextAlign.center,
                      style: const TextStyle(fontFamily: 'monospace'),
                    ),
                  ),
                  if (link.hasPassword) ...<Widget>[
                    const SizedBox(height: 10),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Icon(
                          Icons.lock_rounded,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Ссылка защищена паролем: сообщите пароль получателю отдельно — в QR-коде его нет.',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ],
              ),
            ),
          ),
          actions: <Widget>[
            FilledButton.tonalIcon(
              onPressed: () => unawaited(_copy(url)),
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Копировать ссылку'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _openJournal(ShareLinkView view) async {
    final link = view.link;
    final entries = link.accessLog.reversed.toList(growable: false);
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final scheme = theme.colorScheme;
        final screen = MediaQuery.sizeOf(dialogContext);
        final width = (screen.width - 112).clamp(220.0, 460.0);
        final height = (screen.height - 300).clamp(180.0, 380.0);
        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 20,
            vertical: 16,
          ),
          icon: Icon(Icons.history_rounded, color: scheme.primary),
          title: const Text('Журнал доступа'),
          content: SizedBox(
            width: width,
            height: height,
            child: entries.isEmpty
                ? Center(
                    child: Text(
                      'Журнал доступа пока пуст',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                : ListView.separated(
                    itemCount: entries.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (_, index) {
                      final entry = entries[index];
                      final label = _accessEventLabel(
                        dialogContext,
                        entry.event,
                      );
                      final subtitle = StringBuffer(
                        formatDateTime(entry.at.toLocal()),
                      );
                      final ip = entry.ip;
                      if (ip != null && ip.isNotEmpty) {
                        subtitle.write(' · IP $ip');
                      }
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          _iconForAccessEvent(entry.event),
                          size: 20,
                          color: scheme.primary,
                        ),
                        title: Text(label),
                        subtitle: Text(
                          subtitle.toString(),
                          style: theme.textTheme.bodySmall,
                        ),
                      );
                    },
                  ),
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _copy(String url) async {
    if (url.isEmpty) {
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {
      _snack('Не удалось скопировать ссылку');
      return;
    }
    _snack('Ссылка скопирована в буфер обмена');
  }

  Future<void> _revoke(ShareLinkView view) async {
    if (_mutating) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.link_off_rounded),
        title: const Text('Отозвать ссылку?'),
        content: SizedBox(
          width: (MediaQuery.sizeOf(dialogContext).width - 112).clamp(
            200.0,
            380.0,
          ),
          child: Text(
            'Ссылка на файл «${view.link.fileName}» перестанет работать. '
            'Это действие нельзя отменить.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Отозвать'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _mutating = true);
    try {
      await ref
          .read(appServicesProvider)
          .webAccess
          .revokeShareLink(view.link.id);
      _snack('Ссылка отозвана');
    } catch (error) {
      _snack('Не удалось отозвать ссылку: $error');
    } finally {
      if (mounted) {
        setState(() => _mutating = false);
      }
    }
    await _load();
  }

  Future<void> _revokeAll() async {
    if (_mutating || _links.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.link_off_rounded),
        title: const Text('Отозвать все ссылки?'),
        content: SizedBox(
          width: (MediaQuery.sizeOf(dialogContext).width - 112).clamp(
            200.0,
            380.0,
          ),
          child: const Text(
            'Все активные временные ссылки перестанут работать. '
            'Это действие нельзя отменить.',
          ),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Отозвать'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    setState(() => _mutating = true);
    try {
      await ref.read(appServicesProvider).webAccess.revokeAllShareLinks();
      _snack('Все ссылки отозваны');
    } catch (error) {
      _snack('Не удалось отозвать ссылки: $error');
    } finally {
      if (mounted) {
        setState(() => _mutating = false);
      }
    }
    await _load();
  }

  Future<void> _openCreate() async {
    if (_mutating) {
      return;
    }
    final created = await showDialog<ShareLinkCreated>(
      context: context,
      builder: (_) => const _CreateShareLinkDialog(),
    );
    if (created == null || !mounted) {
      return;
    }
    await _load();
    if (!mounted) {
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => _ShareLinkResultDialog(created: created),
    );
  }

  IconData _iconForCategory(String category) {
    switch (category) {
      case 'photos':
      case 'screenshots':
        return Icons.image_outlined;
      case 'videos':
        return Icons.videocam_outlined;
      case 'documents':
        return Icons.description_outlined;
      default:
        return Icons.insert_drive_file_outlined;
    }
  }

  Widget _buildLinkCard(ShareLinkView view, ThemeData theme) {
    final scheme = theme.colorScheme;
    final link = view.link;
    final now = DateTime.now().toUtc();
    final active = link.isActive(now);
    final url = view.urls.isNotEmpty ? view.urls.first : '';
    final expires = formatDateTime(link.expiresAt.toLocal());
    final downloads = link.isUnlimited
        ? 'Скачано: ${link.downloadCount} · без ограничения'
        : 'Скачано: ${link.downloadCount} из ${link.maxDownloads}';
    final lastAccessAt = link.lastAccessAt;
    final lastAccessIp = link.lastAccessIp;
    final lockedWarning =
        view.locked ||
        link.failedUnlockCount >= ShareLinkService.maxConsecutiveFailedUnlocks;
    String? effectiveReason = link.revokedReason;
    if (effectiveReason == null) {
      if (link.revoked) {
        effectiveReason = ShareLinkRevokeReason.manual;
      } else if (link.isExpired(now)) {
        effectiveReason = ShareLinkRevokeReason.expired;
      } else if (!link.isUnlimited && link.downloadCount >= link.maxDownloads) {
        effectiveReason = ShareLinkRevokeReason.limit;
      }
    }
    final reason = effectiveReason;
    final reasonLabel = reason == null
        ? context.tr('Неактивна')
        : _revokeReasonLabel(context, reason);
    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLow,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Icon(
                  _iconForCategory(link.category),
                  color: active ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    link.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (link.hasPassword) ...<Widget>[
                  const SizedBox(width: 6),
                  Tooltip(
                    message: context.tr('Ссылка защищена паролем'),
                    child: Icon(
                      Icons.lock_rounded,
                      size: 18,
                      color: active ? scheme.primary : scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                if (link.hasPassword)
                  _InfoBadge(
                    icon: Icons.lock_outline_rounded,
                    label: context.tr('Пароль'),
                    background: scheme.secondaryContainer,
                    foreground: scheme.onSecondaryContainer,
                  ),
                if (!active)
                  _InfoBadge(
                    icon: Icons.block_rounded,
                    label: reasonLabel,
                    background: scheme.errorContainer,
                    foreground: scheme.onErrorContainer,
                  ),
                if (active && lockedWarning)
                  _InfoBadge(
                    icon: Icons.lock_clock_rounded,
                    label: context.tr('Временная блокировка'),
                    background: scheme.tertiaryContainer,
                    foreground: scheme.onTertiaryContainer,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              '${formatBytes(link.sizeBytes)} · до $expires',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            Text(
              downloads,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            if (lastAccessAt != null)
              Text(
                'Последний доступ: ${formatDateTime(lastAccessAt.toLocal())}'
                '${lastAccessIp != null && lastAccessIp.isNotEmpty ? ' · IP $lastAccessIp' : ''}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            if (link.hasPassword)
              Text(
                'Разблокировок: ${link.unlockCount} · '
                'ошибок ввода: ${link.failedUnlockCount} · '
                '${link.sessionTtlMinutes == 0 ? 'сессия до конца ссылки' : 'сессия ${link.sessionTtlMinutes} мин'}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            if (!active && link.revokedAt != null)
              Text(
                'Причина: $reasonLabel · '
                '${formatDateTime(link.revokedAt!.toLocal())}',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            if (active && lockedWarning) ...<Widget>[
              const SizedBox(height: 6),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    Icons.warning_amber_rounded,
                    size: 16,
                    color: scheme.error,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'Временная блокировка ввода пароля после серии неверных попыток.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.error,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: <Widget>[
                FilledButton.tonalIcon(
                  onPressed: url.isEmpty || !active
                      ? null
                      : () => unawaited(_copy(url)),
                  icon: const Icon(Icons.copy_rounded, size: 18),
                  label: const Text('Копировать ссылку'),
                ),
                TextButton.icon(
                  onPressed: url.isEmpty || !active
                      ? null
                      : () => unawaited(_openQr(view)),
                  icon: const Icon(Icons.qr_code_2_rounded, size: 18),
                  label: const Text('QR-код'),
                ),
                TextButton.icon(
                  onPressed: () => unawaited(_openJournal(view)),
                  icon: const Icon(Icons.history_rounded, size: 18),
                  label: const Text('Журнал'),
                ),
                if (active)
                  TextButton.icon(
                    onPressed: _mutating
                        ? null
                        : () => unawaited(_revoke(view)),
                    icon: const Icon(Icons.link_off_rounded, size: 18),
                    label: const Text('Отозвать'),
                    style: TextButton.styleFrom(foregroundColor: scheme.error),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(ThemeData theme, ColorScheme scheme) {
    if (_loading && _links.isEmpty) {
      return const SkeletonList(
        itemCount: 3,
        padding: EdgeInsets.zero,
        lines: 2,
      );
    }
    if (_error != null && _links.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.cloud_off_outlined,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              Text(
                'Не удалось загрузить ссылки:\n$_error',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_load()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (_links.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.link_off_rounded,
                size: 44,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 8),
              Text(
                _includeInactive
                    ? 'Временных ссылок пока нет.'
                    : 'Нет активных временных ссылок. Создайте ссылку на файл '
                          'из индекса синхронизации.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        if (_error != null) ...<Widget>[
          Text(
            'Не удалось обновить список: $_error',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
          const SizedBox(height: 6),
        ],
        Expanded(
          child: ListView.separated(
            itemCount: _links.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) =>
                _buildLinkCard(_links[index], theme),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 112).clamp(220.0, 540.0);
    final height = (screen.height - 280).clamp(220.0, 460.0);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      icon: Icon(Icons.link_rounded, color: scheme.primary),
      title: const Text('Временные ссылки на файлы'),
      content: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(
              'Ссылки /s/… открывают выбранный файл без постоянного токена '
              'веб-доступа и перестают работать по истечении срока или после '
              'отзыва.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            SwitchListTile(
              key: const Key('share_links_include_inactive'),
              dense: true,
              visualDensity: VisualDensity.compact,
              contentPadding: EdgeInsets.zero,
              title: const Text('Показать неактивные'),
              subtitle: Text(
                'Отозванные, истёкшие и исчерпавшие лимит',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              value: _includeInactive,
              onChanged: _loading ? null : _setIncludeInactive,
            ),
            const SizedBox(height: 4),
            Expanded(child: _buildBody(theme, scheme)),
          ],
        ),
      ),
      actions: <Widget>[
        if (_links.isNotEmpty)
          TextButton(
            onPressed: _mutating ? null : () => unawaited(_revokeAll()),
            child: const Text('Отозвать все'),
          ),
        TextButton(
          onPressed: _mutating ? null : () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
        FilledButton.icon(
          onPressed: _mutating ? null : () => unawaited(_openCreate()),
          icon: const Icon(Icons.add_link_rounded, size: 18),
          label: const Text('Создать ссылку'),
        ),
      ],
    );
  }
}

/// Диалог выбора файла и параметров новой временной ссылки.
class _CreateShareLinkDialog extends ConsumerStatefulWidget {
  const _CreateShareLinkDialog();

  @override
  ConsumerState<_CreateShareLinkDialog> createState() =>
      _CreateShareLinkDialogState();
}

class _CreateShareLinkDialogState
    extends ConsumerState<_CreateShareLinkDialog> {
  final TextEditingController _searchController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  List<FileIndexEntry> _entries = const <FileIndexEntry>[];
  FileIndexEntry? _selected;
  Duration _ttl = const Duration(hours: 24);
  int _maxDownloads = 0;
  bool _passwordEnabled = false;
  bool _obscurePassword = true;
  int _sessionTtlMinutes = ShareLinkService.defaultSessionTtlMinutes;
  bool _loadingEntries = true;
  bool _creating = false;
  bool _tlsActive = false;
  String? _entriesError;
  String? _createError;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_loadEntries());
      unawaited(_loadTransportSecurity());
    });
  }

  Future<void> _loadTransportSecurity() async {
    if (!mounted) {
      return;
    }
    final web = ref.read(appServicesProvider).webAccess;
    var secure = web.isTlsActive;
    if (!secure && !web.isRunning) {
      try {
        secure = await web.isTlsEnabled();
      } catch (_) {
        secure = false;
      }
    }
    if (!mounted || _tlsActive == secure) {
      return;
    }
    setState(() => _tlsActive = secure);
  }

  @override
  void dispose() {
    _searchController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _loadEntries() async {
    if (!mounted) {
      return;
    }
    setState(() {
      _loadingEntries = true;
      _entriesError = null;
    });
    try {
      final rows = await ref.read(appServicesProvider).db.getAllIndexEntries();
      final active = rows
          .where(
            (row) =>
                row.syncState != SyncFileState.deleted.name &&
                row.syncState != SyncFileState.failed.name,
          )
          .toList();
      active.sort((a, b) => b.modifiedAt.compareTo(a.modifiedAt));
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = active;
        _loadingEntries = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _entriesError = '$error';
        _loadingEntries = false;
      });
    }
  }

  List<FileIndexEntry> _visibleEntries() {
    final query = _searchController.text.trim().toLowerCase();
    final filtered = query.isEmpty
        ? _entries
        : _entries
              .where(
                (entry) => entry.relativePath.toLowerCase().contains(query),
              )
              .toList();
    return filtered.take(100).toList();
  }

  Future<void> _create() async {
    final entry = _selected;
    if (entry == null || _creating) {
      return;
    }
    final password = _passwordEnabled ? _passwordController.text : null;
    final passwordError = ShareLinkService.passwordValidationError(password);
    if (passwordError != null) {
      setState(() => _createError = passwordError);
      return;
    }
    setState(() {
      _creating = true;
      _createError = null;
    });
    try {
      final created = await ref
          .read(appServicesProvider)
          .webAccess
          .createShareLink(
            relativePath: entry.relativePath,
            category: entry.category,
            ttl: _ttl,
            maxDownloads: _maxDownloads,
            password: password,
            sessionTtlMinutes: _sessionTtlMinutes,
          );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(created);
    } on ShareLinkException catch (error) {
      if (mounted) {
        setState(() {
          _createError = error.message;
          _creating = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _createError = 'Не удалось создать ссылку: $error';
          _creating = false;
        });
      }
    }
  }

  Widget _buildEntries(ThemeData theme, ColorScheme scheme) {
    if (_loadingEntries) {
      return const SkeletonList(
        itemCount: 4,
        padding: EdgeInsets.zero,
        lines: 2,
      );
    }
    if (_entriesError != null) {
      return Center(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                'Не удалось загрузить файлы:\n$_entriesError',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_loadEntries()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    final visible = _visibleEntries();
    if (visible.isEmpty) {
      return Center(
        child: Text(
          _searchController.text.trim().isEmpty
              ? 'В индексе синхронизации нет доступных файлов.'
              : 'По запросу ничего не найдено.',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall,
        ),
      );
    }
    return ListView.separated(
      itemCount: visible.length,
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        final entry = visible[index];
        final selected = _selected?.id == entry.id;
        return ListTile(
          dense: true,
          contentPadding: const EdgeInsets.symmetric(horizontal: 4),
          selected: selected,
          leading: Icon(
            selected
                ? Icons.check_circle_rounded
                : Icons.insert_drive_file_outlined,
            color: selected ? scheme.primary : null,
          ),
          title: Text(
            p.basename(entry.relativePath),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Text(
            '${entry.relativePath} · ${formatBytes(entry.size)}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall,
          ),
          onTap: _creating
              ? null
              : () {
                  setState(() => _selected = entry);
                },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 112).clamp(220.0, 500.0);
    final maxHeight = (screen.height - 280).clamp(220.0, 520.0);
    final entriesHeight = (screen.height * 0.22).clamp(110.0, 200.0);
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      icon: const Icon(Icons.add_link_rounded),
      title: const Text('Новая ссылка на файл'),
      content: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                TextField(
                  controller: _searchController,
                  onChanged: (_) {
                    if (mounted) {
                      setState(() {});
                    }
                  },
                  decoration: InputDecoration(
                    labelText: context.tr('Поиск файла'),
                    hintText: context.tr('Начните вводить имя или путь'),
                    prefixIcon: const Icon(Icons.search_rounded),
                    suffixIcon: _searchController.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: context.tr('Очистить'),
                            onPressed: () {
                              setState(() => _searchController.clear());
                            },
                            icon: const Icon(Icons.close_rounded, size: 18),
                          ),
                  ),
                ),
                const SizedBox(height: 8),
                SizedBox(
                  height: entriesHeight,
                  child: _buildEntries(theme, scheme),
                ),
                if (_selected != null) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    'Выбран файл: ${_selected!.relativePath}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.primary,
                    ),
                  ),
                ],
                const SizedBox(height: 8),
                DropdownButtonFormField<Duration>(
                  initialValue: _ttl,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: context.tr('Срок действия'),
                    prefixIcon: const Icon(Icons.schedule_rounded),
                  ),
                  items: const <DropdownMenuItem<Duration>>[
                    DropdownMenuItem<Duration>(
                      value: Duration(minutes: 5),
                      child: Text('5 минут'),
                    ),
                    DropdownMenuItem<Duration>(
                      value: Duration(hours: 1),
                      child: Text('1 час'),
                    ),
                    DropdownMenuItem<Duration>(
                      value: Duration(hours: 24),
                      child: Text('24 часа'),
                    ),
                    DropdownMenuItem<Duration>(
                      value: Duration(days: 7),
                      child: Text('7 дней'),
                    ),
                  ],
                  onChanged: _creating
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() => _ttl = value);
                          }
                        },
                ),
                const SizedBox(height: 8),
                DropdownButtonFormField<int>(
                  initialValue: _maxDownloads,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: context.tr('Лимит скачиваний'),
                    prefixIcon: const Icon(Icons.download_for_offline_outlined),
                  ),
                  items: const <DropdownMenuItem<int>>[
                    DropdownMenuItem<int>(value: 1, child: Text('1 раз')),
                    DropdownMenuItem<int>(value: 3, child: Text('3 раза')),
                    DropdownMenuItem<int>(
                      value: 0,
                      child: Text('Без ограничения'),
                    ),
                  ],
                  onChanged: _creating
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() => _maxDownloads = value);
                          }
                        },
                ),
                const SizedBox(height: 4),
                SwitchListTile(
                  key: const Key('share_link_password_switch'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Защитить паролем'),
                  subtitle: Text(
                    'Пароль вводится на странице ссылки и не попадает в QR-код',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  value: _passwordEnabled,
                  onChanged: _creating
                      ? null
                      : (value) {
                          setState(() {
                            _passwordEnabled = value;
                            if (!value) {
                              _passwordController.clear();
                              _obscurePassword = true;
                            }
                          });
                        },
                ),
                if (_passwordEnabled) ...<Widget>[
                  const SizedBox(height: 4),
                  TextField(
                    key: const Key('share_link_password_field'),
                    controller: _passwordController,
                    obscureText: _obscurePassword,
                    enabled: !_creating,
                    autocorrect: false,
                    enableSuggestions: false,
                    autofillHints: const <String>[AutofillHints.newPassword],
                    onChanged: (_) {
                      if (_createError != null) {
                        setState(() => _createError = null);
                      }
                    },
                    decoration: InputDecoration(
                      labelText: context.tr('Пароль (от 8 до 128 символов)'),
                      prefixIcon: const Icon(Icons.lock_outline_rounded),
                      suffixIcon: IconButton(
                        tooltip: _obscurePassword
                            ? context.tr('Показать пароль')
                            : context.tr('Скрыть пароль'),
                        onPressed: () {
                          setState(() => _obscurePassword = !_obscurePassword);
                        },
                        icon: Icon(
                          _obscurePassword
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Пароль хранится только в виде хеша и не попадает в QR-код. '
                    'Получатель введёт его на странице ссылки.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (!_tlsActive) ...<Widget>[
                    const SizedBox(height: 6),
                    const _PlainHttpShareWarning(
                      key: Key('share_link_plain_http_warning_create'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    key: const Key('share_link_session_ttl'),
                    initialValue: _sessionTtlMinutes,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: context.tr('Сессия после ввода пароля'),
                      prefixIcon: const Icon(Icons.lock_clock_outlined),
                    ),
                    items: const <DropdownMenuItem<int>>[
                      DropdownMenuItem<int>(value: 5, child: Text('5 минут')),
                      DropdownMenuItem<int>(value: 15, child: Text('15 минут')),
                      DropdownMenuItem<int>(value: 30, child: Text('30 минут')),
                      DropdownMenuItem<int>(value: 60, child: Text('1 час')),
                      DropdownMenuItem<int>(
                        value: 0,
                        child: Text('До конца ссылки'),
                      ),
                    ],
                    onChanged: _creating
                        ? null
                        : (value) {
                            if (value != null) {
                              setState(() => _sessionTtlMinutes = value);
                            }
                          },
                  ),
                ],
                if (_createError != null) ...<Widget>[
                  const SizedBox(height: 8),
                  Text(
                    _createError!,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.error,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: _creating ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _selected == null || _creating ? null : _create,
          child: _creating
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Создать'),
        ),
      ],
    );
  }
}

/// Диалог с созданной ссылкой: URL, кнопка копирования и QR-код.
class _ShareLinkResultDialog extends StatefulWidget {
  const _ShareLinkResultDialog({required this.created});

  final ShareLinkCreated created;

  @override
  State<_ShareLinkResultDialog> createState() => _ShareLinkResultDialogState();
}

class _ShareLinkResultDialogState extends State<_ShareLinkResultDialog> {
  bool _copied = false;

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _copy(String url) async {
    if (url.isEmpty) {
      return;
    }
    try {
      await Clipboard.setData(ClipboardData(text: url));
    } catch (_) {
      _snack('Не удалось скопировать ссылку');
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() => _copied = true);
    _snack('Ссылка скопирована в буфер обмена');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final link = widget.created.link;
    final urls = widget.created.urls;
    final url = urls.isNotEmpty ? urls.first : '';
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 112).clamp(220.0, 420.0);
    final limitText = link.isUnlimited
        ? 'без ограничения'
        : 'скачиваний: ${link.maxDownloads}';
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
      icon: Icon(Icons.check_circle_outline_rounded, color: scheme.primary),
      title: const Text('Ссылка создана'),
      content: SizedBox(
        width: width,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Text(
                link.fileName,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 4),
              Text(
                'Действует до ${formatDateTime(link.expiresAt.toLocal())} · '
                '$limitText',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              if (link.hasPassword) ...<Widget>[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.lock_rounded,
                        size: 18,
                        color: scheme.onSecondaryContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              'Ссылка защищена паролем',
                              style: theme.textTheme.bodyMedium?.copyWith(
                                fontWeight: FontWeight.w600,
                                color: scheme.onSecondaryContainer,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Сообщите пароль получателю отдельно: он не '
                              'содержится в QR-коде и не показывается здесь.',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSecondaryContainer,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                if (!widget.created.tlsActive) ...<Widget>[
                  const SizedBox(height: 8),
                  const _PlainHttpShareWarning(
                    key: Key('share_link_plain_http_warning_result'),
                  ),
                ],
              ],
              const SizedBox(height: 12),
              if (url.isNotEmpty)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: QrImageView(
                    data: url,
                    version: QrVersions.auto,
                    size: 180,
                    backgroundColor: Colors.white,
                  ),
                ),
              const SizedBox(height: 10),
              if (url.isNotEmpty)
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerLow,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: SelectableText(
                    url,
                    textAlign: TextAlign.center,
                    style: const TextStyle(fontFamily: 'monospace'),
                  ),
                ),
              if (urls.length > 1) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  'Другие адреса: ${urls.skip(1).join(' · ')}',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        if (url.isNotEmpty)
          FilledButton.tonalIcon(
            onPressed: () => unawaited(_copy(url)),
            icon: Icon(
              _copied ? Icons.check_rounded : Icons.copy_rounded,
              size: 18,
            ),
            label: Text(_copied ? 'Скопировано' : 'Копировать ссылку'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Готово'),
        ),
      ],
    );
  }
}

/// Честное предупреждение для парольных ссылок по открытому HTTP: пароль и
/// cookie сессии передаются по локальной сети без шифрования.
class _PlainHttpShareWarning extends StatelessWidget {
  const _PlainHttpShareWarning({super.key});

  static const String message =
      'Пароль и cookie передаются по сети; без HTTPS в локальной сети трафик '
      'не шифруется — включите HTTPS в настройках веб-доступа.';

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.all(10),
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
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onErrorContainer,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _InfoBadge extends StatelessWidget {
  const _InfoBadge({
    required this.icon,
    required this.label,
    required this.background,
    required this.foreground,
  });

  final IconData icon;
  final String label;
  final Color background;
  final Color foreground;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      label: label,
      child: ExcludeSemantics(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 13, color: foreground),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  label,
                  style: Theme.of(context).textTheme.labelSmall?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

IconData _iconForAccessEvent(String event) {
  switch (event) {
    case ShareLinkAccessEvent.unlocked:
      return Icons.lock_open_rounded;
    case ShareLinkAccessEvent.download:
      return Icons.download_rounded;
    case ShareLinkAccessEvent.denied:
      return Icons.password_rounded;
    case ShareLinkAccessEvent.locked:
      return Icons.lock_clock_rounded;
    case ShareLinkAccessEvent.revoked:
      return Icons.link_off_rounded;
    case ShareLinkAccessEvent.expired:
      return Icons.timer_off_outlined;
    default:
      return Icons.history_rounded;
  }
}

String _revokeReasonLabel(BuildContext context, String reason) {
  switch (reason) {
    case ShareLinkRevokeReason.manual:
      return context.tr('Отозвана');
    case ShareLinkRevokeReason.limit:
      return context.tr('Лимит скачиваний исчерпан');
    case ShareLinkRevokeReason.expired:
      return context.tr('Срок действия истёк');
    case ShareLinkRevokeReason.locked:
      return context.tr('Заблокирована');
    case ShareLinkRevokeReason.replaced:
      return context.tr('Заменена');
    default:
      return context.tr('Неактивна');
  }
}

String _accessEventLabel(BuildContext context, String event) {
  switch (event) {
    case ShareLinkAccessEvent.unlocked:
      return context.tr('Разблокировка');
    case ShareLinkAccessEvent.download:
      return context.tr('Скачивание');
    case ShareLinkAccessEvent.denied:
      return context.tr('Неверный пароль');
    case ShareLinkAccessEvent.locked:
      return context.tr('Блокировка');
    case ShareLinkAccessEvent.revoked:
      return context.tr('Отзыв ссылки');
    case ShareLinkAccessEvent.expired:
      return context.tr('Срок действия истёк');
    default:
      return event;
  }
}
