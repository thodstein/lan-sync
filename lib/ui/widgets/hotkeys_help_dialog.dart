/// Справка по горячим клавишам и полезным действиям (F1).
library;

import 'package:flutter/services.dart' show LogicalKeyboardKey;

import '../l10n_ui.dart';

/// Открывает диалог со справкой по горячим клавишам.
Future<void> showHotkeysHelpDialog(BuildContext context) {
  return showDialog<void>(
    context: context,
    barrierColor: Colors.black.withValues(alpha: 0.45),
    builder: (_) => const HotkeysHelpDialog(),
  );
}

class _HotkeyEntry {
  const _HotkeyEntry({
    required this.keys,
    required this.title,
    required this.description,
  });

  final String keys;
  final String title;
  final String description;
}

class _TipEntry {
  const _TipEntry({
    required this.icon,
    required this.title,
    required this.description,
  });

  final IconData icon;
  final String title;
  final String description;
}

/// Диалог-справка: список горячих клавиш и краткий обзор полезных действий.
class HotkeysHelpDialog extends StatelessWidget {
  const HotkeysHelpDialog({super.key});

  static const List<_HotkeyEntry> _hotkeys = <_HotkeyEntry>[
    _HotkeyEntry(
      keys: 'Ctrl+K',
      title: 'Командная палитра',
      description: 'Глобальный поиск по файлам, Vault, контактам, LAN-чату, журналу и действиям.',
    ),
    _HotkeyEntry(
      keys: 'Ctrl+R',
      title: 'Синхронизировать сейчас',
      description:
          'Запустить синхронизацию со всеми сопряжёнными устройствами.',
    ),
    _HotkeyEntry(
      keys: 'Ctrl+P',
      title: 'Пауза / возобновить',
      description: 'Приостановить или продолжить автоматическую синхронизацию.',
    ),
    _HotkeyEntry(
      keys: 'Ctrl+L',
      title: 'Заблокировать приложение',
      description: 'Закрыть интерфейс экраном PIN-кода или биометрии.',
    ),
    _HotkeyEntry(
      keys: 'Ctrl+/',
      title: 'Поиск по настройкам',
      description: 'Найти раздел настроек или инструмент и сразу открыть его.',
    ),
    _HotkeyEntry(
      keys: 'Ctrl+1…6',
      title: 'Переключение разделов',
      description: 'Быстрый переход к дашборду, категориям, паролям, чату, устройствам и журналу.',
    ),
    _HotkeyEntry(
      keys: 'F1',
      title: 'Справка',
      description: 'Показать этот список горячих клавиш и подсказок.',
    ),
    _HotkeyEntry(
      keys: 'Esc',
      title: 'Закрыть',
      description: 'Закрыть открытый диалог или нижний лист.',
    ),
  ];

  static const List<_TipEntry> _tips = <_TipEntry>[
    _TipEntry(
      icon: Icons.devices_rounded,
      title: 'Мои устройства',
      description:
          'Статус сопряжённых устройств, синхронизация и поиск устройства.',
    ),
    _TipEntry(
      icon: Icons.monitor_heart_outlined,
      title: 'Диагностика и здоровье',
      description: 'Самопроверка сети, журналы диагностики и восстановление.',
    ),
    _TipEntry(
      icon: Icons.link_rounded,
      title: 'Ссылки для скачивания',
      description: 'Временные ссылки на файлы для открытия в браузере.',
    ),
    _TipEntry(
      icon: Icons.swap_vert_rounded,
      title: 'Центр передач',
      description: 'Активные, завершённые и ошибочные передачи на дашборде.',
    ),
  ];

  Widget _buildHotkeyRow(ThemeData theme, _HotkeyEntry entry) {
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: 86,
            child: Align(
              alignment: Alignment.topLeft,
              child: _KeyCap(entry.keys),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  entry.title,
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  entry.description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTipRow(ThemeData theme, _TipEntry entry) {
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(entry.icon, size: 20, color: scheme.primary),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  entry.title,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  entry.description,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final width = (MediaQuery.sizeOf(context).width - 96)
        .clamp(260.0, 520.0)
        .toDouble();
    final sectionStyle = theme.textTheme.labelMedium?.copyWith(
      color: scheme.primary,
      fontWeight: FontWeight.w700,
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () {
          Navigator.of(context).maybePop();
        },
      },
      child: Focus(
        autofocus: true,
        child: AlertDialog(
          icon: const Icon(Icons.keyboard_alt_outlined),
          title: const Text('Горячие клавиши и подсказки'),
          content: SizedBox(
            width: width,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text('Горячие клавиши', style: sectionStyle),
                  const SizedBox(height: 10),
                  for (final entry in _hotkeys) _buildHotkeyRow(theme, entry),
                  const Divider(height: 24),
                  Text('Полезные действия', style: sectionStyle),
                  const SizedBox(height: 10),
                  for (final tip in _tips) _buildTipRow(theme, tip),
                  const SizedBox(height: 4),
                  Text(
                    'На Android без клавиатуры эти разделы и инструменты доступны в меню «Ещё» нижней панели.',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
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
        ),
      ),
    );
  }
}

class _KeyCap extends StatelessWidget {
  const _KeyCap(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: scheme.outlineVariant),
      ),
      child: Text(
        label,
        maxLines: 1,
        style: theme.textTheme.labelMedium?.copyWith(
          color: scheme.onSurface,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }
}
