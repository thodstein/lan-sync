/// Приветственный онбординг первого запуска.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n_ui.dart';

import '../../core/database/app_database.dart';
import '../providers.dart';
import 'expressive.dart';

class OnboardingDialog extends ConsumerWidget {
  const OnboardingDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    Widget step(IconData icon, String title, String text, {int tone = 0}) {
      final Color container;
      final Color onContainer;
      switch (tone % 3) {
        case 1:
          container = scheme.tertiaryContainer;
          onContainer = scheme.onTertiaryContainer;
        case 2:
          container = scheme.secondaryContainer;
          onContainer = scheme.onSecondaryContainer;
        default:
          container = scheme.primaryContainer;
          onContainer = scheme.onPrimaryContainer;
      }
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: container,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, size: 21, color: onContainer),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      title,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      text,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      );
    }

    return AlertDialog(
      contentPadding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ExpressiveSurface(
                padding: const EdgeInsets.all(16),
                radius: 20,
                child: Row(
                  children: <Widget>[
                    const LanSyncBrandMark(size: 54),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Text(
                            'Добро пожаловать в LAN Sync',
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w800,
                              letterSpacing: -0.2,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            'Локальная синхронизация файлов, контактов и паролей между ПК и смартфоном без облака. Три шага для старта:',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 14),
              step(
                Icons.qr_code_2_rounded,
                '1. Сопрягите устройства',
                'На ПК откройте «Устройства и безопасность» → «Создать QR-код и 6-значный код», на Android отсканируйте QR или введите код. На ПК один раз запустите scripts\\setup_windows_firewall.ps1 от имени администратора.',
                tone: 0,
              ),
              step(
                Icons.folder_copy_rounded,
                '2. Выберите категории и папки',
                'В «Категории и папки» укажите корневую папку ПК, направления синхронизации, пороги батареи/диска и лимит скорости. По умолчанию безопасно: синхронизация удалений выключена.',
                tone: 1,
              ),
              step(
                Icons.shield_rounded,
                '3. Данные под защитой',
                'Весь трафик шифруется E2EE (X25519 + Ed25519 + AES-256-GCM). Пароли хранятся в Vault с Recovery Key, экран блокировки и раздел «Пароли» защищены FLAG_SECURE.',
                tone: 2,
              ),
              const SizedBox(height: 2),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Color.alphaBlend(
                    scheme.primary.withValues(alpha: 0.10),
                    scheme.surfaceContainerLow,
                  ),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Icon(
                      Icons.auto_awesome_rounded,
                      size: 18,
                      color: scheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'Все данные и настройки сохраняются при обновлениях приложения — переустанавливать его не нужно.',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FilledButton.icon(
          onPressed: () async {
            await ref
                .read(appServicesProvider)
                .db
                .setKv(KvKeys.onboardingSeen, 'true');
            if (context.mounted) {
              Navigator.of(context).pop();
            }
          },
          icon: const Icon(Icons.check_rounded),
          label: const Text('Начать пользоваться'),
        ),
      ],
    );
  }
}
