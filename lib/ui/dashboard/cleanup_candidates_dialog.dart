/// Диалог предпросмотра файлов, подтверждённых на ПК для очистки телефона.
library;

import '../l10n_ui.dart';

import '../../core/models/enums.dart';
import '../../core/models/file_models.dart';
import '../../core/utils/path_sanitizer.dart';
import '../ui_formatters.dart';

class CleanupCandidatesDialog extends StatelessWidget {
  const CleanupCandidatesDialog({super.key, required this.plan});

  final CleanupPlan plan;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.cleaning_services_rounded),
      title: Text('Файлы к удалению с телефона (${plan.candidates.length})'),
      content: SizedBox(
        width: 640,
        height: 440,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(
              'Старше ${plan.olderThanDays} дн. · подтверждено на ПК сверкой SHA-256 · '
              'можно освободить ${formatBytes(plan.totalBytes)}. После удаления файлы исчезнут с телефона, '
              'копии на ПК останутся. Не прошли сверку: ${plan.skippedUnverified}.',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 10),
            Expanded(
              child: plan.candidates.isEmpty
                  ? Center(
                      child: Text(
                        'Подтверждённых файлов для удаления нет',
                        style: theme.textTheme.bodyMedium,
                      ),
                    )
                  : ListView.separated(
                      itemCount: plan.candidates.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = plan.candidates[index];
                        return ListTile(
                          dense: true,
                          leading: Icon(
                            item.category == FileCategory.videos
                                ? Icons.videocam_outlined
                                : Icons.image_outlined,
                          ),
                          title: Text(
                            PathSanitizer.fileNameOf(item.relativePath),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${item.category.label} · ${formatBytes(item.size)} · ${formatDateTime(item.modifiedAt)}',
                            style: theme.textTheme.bodySmall,
                          ),
                          trailing: Text(
                            formatBytes(item.size),
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        );
                      },
                    ),
            ),
          ],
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
