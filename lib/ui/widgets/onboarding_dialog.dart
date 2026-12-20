/// Приветственный онбординг первого запуска.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';
import '../providers.dart';

class OnboardingDialog extends ConsumerWidget {
  const OnboardingDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    Widget step(IconData icon, String title, String text) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            CircleAvatar(
              radius: 18,
              backgroundColor: scheme.primaryContainer,
              child: Icon(icon, size: 18, color: scheme.onPrimaryContainer),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    title,
                    style: theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w700),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    text,
                    style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    }

    return AlertDialog(
      icon: const Icon(Icons.sync_lock_rounded),
      title: const Text('Добро пожаловать в LAN Sync'),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Локальная синхронизация файлов, контактов и паролей между ПК и смартфоном без облака. Три шага для старта:',
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 14),
              step(
                Icons.qr_code_2_rounded,
                '1. Сопрягите устройства',
                'На ПК откройте «Устройства и безопасность» → «Создать QR-код и 6-значный код», на Android отсканируйте QR или введите код. На ПК один раз запустите scripts\\setup_windows_firewall.ps1 от имени администратора.',
              ),
              step(
                Icons.folder_copy_rounded,
                '2. Выберите категории и папки',
                'В «Категории и папки» укажите корневую папку ПК, направления синхронизации, пороги батареи/диска и лимит скорости. По умолчанию безопасно: синхронизация удалений выключена.',
              ),
              step(
                Icons.shield_rounded,
                '3. Данные под защитой',
                'Весь трафик шифруется E2EE (X25519 + Ed25519 + AES-256-GCM). Пароли хранятся в Vault с Recovery Key, экран блокировки и раздел «Пароли» защищены FLAG_SECURE.',
              ),
              Text(
                'Все данные и настройки сохраняются при обновлениях приложения — переустанавливать его не нужно.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.primary,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        FilledButton.icon(
          onPressed: () async {
            await ref.read(appServicesProvider).db.setKv(KvKeys.onboardingSeen, 'true');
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
