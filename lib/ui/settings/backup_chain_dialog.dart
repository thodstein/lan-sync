/// Диалог инкрементальных резервных копий: цепочка «полный + инкременты»,
/// восстановление на точку, проверка целостности, ротация ключа и ретенция.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/backup/incremental_backup_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class BackupChainDialog extends ConsumerStatefulWidget {
  const BackupChainDialog({super.key});

  @override
  ConsumerState<BackupChainDialog> createState() => _BackupChainDialogState();
}

class _BackupChainDialogState extends ConsumerState<BackupChainDialog> {
  List<BackupChainPoint> _points = const <BackupChainPoint>[];
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _status;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_reload());
      }
    });
  }

  Future<void> _reload() async {
    final service = ref.read(appServicesProvider).incrementalBackup;
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    if (service == null) {
      if (mounted) {
        setState(() {
          _loading = false;
          _points = const <BackupChainPoint>[];
        });
      }
      return;
    }
    try {
      final points = await service.listPoints();
      if (!mounted) {
        return;
      }
      setState(() {
        _points = points;
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '$error';
        });
      }
    }
  }

  Future<String?> _askPassphrase({required String title, String? initial}) {
    return showDialog<String>(
      context: context,
      builder: (_) => _PassphraseDialog(title: title, initial: initial),
    );
  }

  Future<void> _run(
    String label,
    Future<String?> Function(IncrementalBackupService service) action,
  ) async {
    final service = ref.read(appServicesProvider).incrementalBackup;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      final message = await action(service);
      final points = await service.listPoints();
      if (!mounted) {
        return;
      }
      setState(() {
        _points = points;
        _busy = false;
        _status = message;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _create({required bool full}) async {
    final passphrase = await _askPassphrase(
      title: full ? 'Новая полная точка цепочки' : 'Новый инкремент',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    await _run('Создание точки', (service) async {
      final point = await service.createIncrementalBackup(
        passphrase: passphrase,
        forceFull: full,
      );
      return 'Создана точка ${point.id} (${point.isFull ? 'полная' : 'инкремент'}, ${formatBytes(point.sizeBytes)}).';
    });
  }

  Future<void> _verify() async {
    final passphrase = await _askPassphrase(title: 'Проверка цепочки');
    if (passphrase == null || !mounted) {
      return;
    }
    await _run('Проверка цепочки', (service) async {
      final report = await service.verifyChain(passphrase: passphrase);
      if (!report.valid) {
        throw StateError(
          'Цепочка повреждена${report.brokenPointId == null ? '' : ' на точке ${report.brokenPointId}'}: ${report.error ?? 'ошибка'}',
        );
      }
      return 'Цепочка цела: точек ${report.points}, строк ${report.totalRows}.';
    });
  }

  Future<void> _restore(BackupChainPoint point) async {
    final passphrase = await _askPassphrase(
      title: 'Восстановление на точку ${point.id}',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.restore_rounded),
        title: const Text('Восстановить базу данных?'),
        content: Text(
          'Текущие данные будут заменены состоянием на ${formatDateTime(point.createdAt.toLocal())} (${point.isFull ? 'полная точка' : 'инкремент'}). Сначала проверьте цепочку и сделайте свежую копию.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Восстановить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _run('Восстановление', (service) async {
      final result = await service.restorePoint(
        pointId: point.id,
        passphrase: passphrase,
      );
      return 'Восстановлено на точку ${result.pointId}: таблиц ${result.tablesRestored}, строк ${result.rowsRestored}.';
    });
  }

  Future<void> _rotate() async {
    final passphrase = await _askPassphrase(
      title: 'Ротация ключа цепочки: текущая фраза',
    );
    if (passphrase == null || !mounted) {
      return;
    }
    final newPassphrase = await _askPassphrase(
      title: 'Новая парольная фраза (можно оставить прежней)',
      initial: passphrase,
    );
    if (newPassphrase == null || !mounted) {
      return;
    }
    await _run('Ротация ключа', (service) async {
      final result = await service.rotateChainKey(
        passphrase: passphrase,
        newPassphrase: newPassphrase == passphrase ? null : newPassphrase,
      );
      return 'Ключ цепочки ротирован: новая эпоха ${result.newEpoch}.';
    });
  }

  Future<void> _prune() async {
    final retention = await ref
        .read(appServicesProvider)
        .backup
        .retentionCount();
    if (!mounted) {
      return;
    }
    await _run('Очистка старых точек', (service) async {
      final result = await service.pruneChain(keep: retention);
      return 'Удалено точек: ${result.removedCount}, осталось: ${result.keptCount}.';
    });
  }

  Future<void> _cleanupTemp() async {
    await _run('Очистка временных файлов', (service) async {
      final removed = await service.cleanupTempFiles();
      return 'Удалено временных файлов: $removed.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 48).clamp(300.0, 720.0).toDouble();
    final height = (screen.height * 0.76).clamp(280.0, 640.0).toDouble();
    final service = ref.read(appServicesProvider).incrementalBackup;
    return AlertDialog(
      icon: const Icon(Icons.account_tree_outlined),
      title: const Text('Инкрементальные резервные копии'),
      content: SizedBox(
        width: width,
        height: height,
        child: service == null
            ? const Center(
                child: Text('Сервис инкрементальных копий недоступен'),
              )
            : _loading
            ? const Center(child: CircularProgressIndicator())
            : ListView(
                children: <Widget>[
                  Text(
                    'Цепочка «полный снимок + инкременты»: каждая точка шифруется AES-256-GCM ключом эпохи, ключ оборачивается вашей парольной фразой (PBKDF2 ≥ 100 000). Восстановление возможно на любую точку.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      height: 1.4,
                    ),
                  ),
                  const SizedBox(height: 10),
                  if (_error != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.errorContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onErrorContainer,
                        ),
                      ),
                    ),
                  if (_status != null)
                    Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.primaryContainer,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Text(
                        _status!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onPrimaryContainer,
                        ),
                      ),
                    ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      FilledButton.icon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_create(full: true)),
                        icon: const Icon(Icons.add_circle_outline_rounded),
                        label: const Text('Полная точка'),
                      ),
                      FilledButton.tonalIcon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_create(full: false)),
                        icon: const Icon(Icons.add_rounded),
                        label: const Text('Инкремент'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => unawaited(_verify()),
                        icon: const Icon(Icons.verified_outlined),
                        label: const Text('Проверить цепочку'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => unawaited(_rotate()),
                        icon: const Icon(Icons.key_rounded),
                        label: const Text('Ротация ключа'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : () => unawaited(_prune()),
                        icon: const Icon(Icons.cleaning_services_outlined),
                        label: const Text('Очистить старые'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(_cleanupTemp()),
                        icon: const Icon(Icons.delete_sweep_outlined),
                        label: const Text('Временные файлы'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  if (_points.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'Точек пока нет. Создайте полную точку — далее будут добавляться инкременты.',
                      ),
                    )
                  else
                    for (final point in _points.reversed)
                      Card(
                        elevation: 0,
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: Icon(
                            point.isFull
                                ? Icons.inventory_2_rounded
                                : Icons.playlist_add_rounded,
                            color: scheme.primary,
                          ),
                          title: Text(
                            '${point.isFull ? 'Полная' : 'Инкремент'} · ${point.id}',
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          subtitle: Text(
                            '${formatDateTime(point.createdAt.toLocal())} · ${formatBytes(point.sizeBytes)}'
                            '${point.isIncremental ? ' · +${point.upsertedRows}/-${point.deletedRows}' : ''}'
                            ' · ${point.deviceName}',
                            style: theme.textTheme.bodySmall,
                          ),
                          trailing: IconButton(
                            tooltip: context.tr('Восстановить'),
                            onPressed: _busy
                                ? null
                                : () => unawaited(_restore(point)),
                            icon: const Icon(Icons.restore_rounded),
                          ),
                        ),
                      ),
                ],
              ),
      ),
      actions: <Widget>[
        TextButton.icon(
          onPressed: _busy ? null : () => unawaited(_reload()),
          icon: const Icon(Icons.refresh_rounded),
          label: const Text('Обновить'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

class _PassphraseDialog extends StatefulWidget {
  const _PassphraseDialog({required this.title, this.initial});

  final String title;
  final String? initial;

  @override
  State<_PassphraseDialog> createState() => _PassphraseDialogState();
}

class _PassphraseDialogState extends State<_PassphraseDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial ?? '',
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.password_rounded),
      title: Text(widget.title),
      content: SizedBox(
        width: 380,
        child: TextField(
          controller: _controller,
          obscureText: true,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Парольная фраза (минимум 8 символов)',
          ),
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Продолжить'),
        ),
      ],
    );
  }
}
