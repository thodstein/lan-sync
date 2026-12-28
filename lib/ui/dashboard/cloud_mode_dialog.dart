/// Облачный режим «в одно нажатие»: тумблер, явное согласие на мобильные
/// данные, лимиты/квитанции, kill switch и настройки сети.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../network/relay/cloud_mode_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

/// Включает/выключает облачный режим в одно нажатие. При первом включении
/// показывает явное согласие (облако + мобильные данные) и не запускает
/// туннель без подтверждения.
Future<void> toggleCloudMode(BuildContext context, WidgetRef ref) async {
  final services = ref.read(appServicesProvider);
  final cloud = services.cloudMode;
  if (cloud == null) {
    _showSnack(context, 'Облачный режим недоступен в этой сборке');
    return;
  }
  try {
    final status = await cloud.initialize();
    if (!context.mounted) {
      return;
    }
    if (status.settings.killSwitch) {
      _showSnack(
        context,
        'Kill switch активен — откройте настройки облака и сбросьте его.',
      );
      await showDialog<void>(
        context: context,
        builder: (_) => const CloudModeDialog(),
      );
      return;
    }
    if (status.enabled) {
      final next = await cloud.disable();
      if (context.mounted) {
        _showSnack(context, 'Облачный режим выключен');
      }
      if (next.state == CloudModeState.error) {
        // Состояние уже отражено в UI.
      }
      return;
    }
    if (!status.settings.consentAccepted) {
      final consent = await showDialog<_CloudConsentResult>(
        context: context,
        builder: (_) => const _CloudConsentDialog(),
      );
      if (consent == null || !context.mounted) {
        return;
      }
      await cloud.acceptConsent(
        allowMobileData: consent.mobileDataAllowed,
        allowRoaming: consent.roamingAllowed,
      );
    }
    final next = await cloud.enable();
    if (!context.mounted) {
      return;
    }
    if (next.state == CloudModeState.needsConsent) {
      _showSnack(context, 'Нужно подтвердить согласие на облачный режим');
    } else if (next.state == CloudModeState.error) {
      _showSnack(
        context,
        next.settings.enabled
            ? (next.reason ?? 'Облачный режим недоступен')
            : 'Облачный режим включён',
      );
    } else {
      _showSnack(
        context,
        next.state == CloudModeState.active
            ? 'Облачный режим включён'
            : 'Облачный режим включён: ${next.reason ?? next.state.name}',
      );
    }
  } catch (error) {
    if (context.mounted) {
      _showSnack(context, 'Не удалось переключить облако: $error');
    }
  }
}

class _CloudConsentResult {
  const _CloudConsentResult({
    required this.mobileDataAllowed,
    required this.roamingAllowed,
  });

  final bool mobileDataAllowed;
  final bool roamingAllowed;
}

class _CloudConsentDialog extends StatefulWidget {
  const _CloudConsentDialog();

  @override
  State<_CloudConsentDialog> createState() => _CloudConsentDialogState();
}

class _CloudConsentDialogState extends State<_CloudConsentDialog> {
  bool _mobile = true;
  bool _roaming = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.cloud_outlined),
      title: const Text('Включить облачный режим?'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Облако позволяет синхронизироваться с сопряжёнными устройствами вне домашней сети через relay. Трафик остаётся зашифрованным E2EE; relay видит только метаданные подключения. Мобильный трафик расходует тариф оператора.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 12),
              CheckboxListTile(
                value: _mobile,
                onChanged: (value) => setState(() => _mobile = value ?? false),
                contentPadding: EdgeInsets.zero,
                title: const Text('Разрешить мобильные данные'),
                subtitle: const Text(
                  'Без этого облако работает только по Wi-Fi.',
                ),
              ),
              CheckboxListTile(
                value: _roaming,
                onChanged: (value) => setState(() => _roaming = value ?? false),
                contentPadding: EdgeInsets.zero,
                title: const Text('Разрешить роуминг'),
                subtitle: const Text(
                  'В роуминге трафик может быть значительно дороже.',
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          onPressed: () => Navigator.of(context).pop(
            _CloudConsentResult(
              mobileDataAllowed: _mobile,
              roamingAllowed: _roaming,
            ),
          ),
          icon: const Icon(Icons.check_rounded),
          label: const Text('Согласен, включить'),
        ),
      ],
    );
  }
}

/// Диалог настроек облачного режима.
class CloudModeDialog extends ConsumerStatefulWidget {
  const CloudModeDialog({super.key});

  @override
  ConsumerState<CloudModeDialog> createState() => _CloudModeDialogState();
}

class _CloudModeDialogState extends ConsumerState<CloudModeDialog> {
  CloudModeStatus? _status;
  StreamSubscription<CloudModeStatus>? _sub;
  final TextEditingController _limitController = TextEditingController();
  final TextEditingController _relayController = TextEditingController();
  bool _busy = false;
  bool _limitInitialized = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_init());
      }
    });
  }

  Future<void> _init() async {
    final services = ref.read(appServicesProvider);
    final cloud = services.cloudMode;
    if (cloud == null) {
      setState(() => _error = 'Облачный режим недоступен в этой сборке');
      return;
    }
    _sub = cloud.statusStream.listen((status) {
      if (mounted) {
        setState(() => _status = status);
      }
    });
    try {
      final status = await cloud.initialize();
      final url = await services.db.getKv(KvKeys.relayUrl) ?? '';
      if (!mounted) {
        return;
      }
      _relayController.text = url;
      if (!_limitInitialized) {
        _limitInitialized = true;
        _limitController.text = status.settings.monthlyLimitMb <= 0
            ? ''
            : '${status.settings.monthlyLimitMb}';
      }
      setState(() {
        _status = status;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() => _error = '$error');
      }
    }
  }

  @override
  void dispose() {
    unawaited(_sub?.cancel());
    _limitController.dispose();
    _relayController.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<CloudModeStatus> Function(CloudModeService) op,
  ) async {
    final cloud = ref.read(appServicesProvider).cloudMode;
    if (cloud == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final status = await op(cloud);
      if (mounted) {
        setState(() {
          _status = status;
          _busy = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = '$error';
        });
      }
    }
  }

  Future<void> _saveLimit() async {
    final parsed = int.tryParse(_limitController.text.trim()) ?? 0;
    await _run((cloud) => cloud.setMonthlyLimitMb(parsed.clamp(0, 1000000)));
    if (mounted) {
      _showSnack(context, 'Лимит трафика сохранён');
    }
  }

  Future<void> _saveRelay() async {
    final services = ref.read(appServicesProvider);
    final raw = _relayController.text.trim();
    final parsed = Uri.tryParse(raw);
    if (raw.isNotEmpty &&
        (parsed == null ||
            !(parsed.scheme == 'ws' || parsed.scheme == 'wss') ||
            parsed.host.isEmpty)) {
      setState(() => _error = 'URL relay должен начинаться с ws:// или wss://');
      return;
    }
    await services.db.setKv(KvKeys.relayUrl, raw);
    await _run((cloud) => cloud.refreshNow());
    if (mounted) {
      _showSnack(context, 'Адрес relay сохранён');
    }
  }

  Future<void> _acceptConsent() async {
    final consent = await showDialog<_CloudConsentResult>(
      context: context,
      builder: (_) => const _CloudConsentDialog(),
    );
    if (consent == null || !mounted) {
      return;
    }
    await _run(
      (cloud) => cloud.acceptConsent(
        allowMobileData: consent.mobileDataAllowed,
        allowRoaming: consent.roamingAllowed,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final screen = MediaQuery.sizeOf(context);
    final width = (screen.width - 48).clamp(300.0, 680.0).toDouble();
    final height = (screen.height * 0.74).clamp(280.0, 640.0).toDouble();
    final status = _status;
    final settings = status?.settings;
    final cloud = ref.read(appServicesProvider).cloudMode;
    final stateLabel = _stateLabel(status?.state);
    return AlertDialog(
      icon: const Icon(Icons.cloud_outlined),
      title: const Text('Облачный режим'),
      content: SizedBox(
        width: width,
        height: height,
        child: cloud == null
            ? Center(child: Text(_error ?? 'Облачный режим недоступен'))
            : status == null
            ? Center(
                child: _error != null
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          Text(_error!, textAlign: TextAlign.center),
                          const SizedBox(height: 12),
                          OutlinedButton.icon(
                            onPressed: () => unawaited(_init()),
                            icon: const Icon(Icons.refresh_rounded),
                            label: const Text('Повторить'),
                          ),
                        ],
                      )
                    : const CircularProgressIndicator(),
              )
            : ListView(
                children: <Widget>[
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color:
                          (status.state == CloudModeState.active
                                  ? scheme.primary
                                  : scheme.tertiary)
                              .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          status.state == CloudModeState.active
                              ? Icons.cloud_done_rounded
                              : Icons.cloud_queue_rounded,
                          color: status.state == CloudModeState.active
                              ? scheme.primary
                              : scheme.tertiary,
                          size: 28,
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                stateLabel,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                status.reason ??
                                    _routeLabel(status.activeRoute),
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Switch(
                          value: settings?.enabled ?? false,
                          onChanged: _busy
                              ? null
                              : (_) => unawaited(toggleCloudMode(context, ref)),
                        ),
                      ],
                    ),
                  ),
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Text(
                        _error!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                  if (!(settings?.consentAccepted ?? false)) ...<Widget>[
                    Card(
                      elevation: 0,
                      margin: const EdgeInsets.only(bottom: 10),
                      child: ListTile(
                        leading: const Icon(Icons.privacy_tip_outlined),
                        title: const Text('Нужно явное согласие'),
                        subtitle: const Text(
                          'Подтвердите облако и правила мобильного трафика.',
                        ),
                        trailing: FilledButton.tonal(
                          onPressed: _busy
                              ? null
                              : () => unawaited(_acceptConsent()),
                          child: const Text('Согласиться'),
                        ),
                      ),
                    ),
                  ],
                  if (settings != null) ...<Widget>[
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Мобильные данные разрешены'),
                      subtitle: const Text(
                        'Расходует трафик оператора; без согласия — только Wi-Fi.',
                      ),
                      value: settings.mobileDataAllowed,
                      onChanged: _busy
                          ? null
                          : (value) => unawaited(
                              _run(
                                (cloud) => cloud.setMobileDataAllowed(value),
                              ),
                            ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Роуминг разрешён'),
                      subtitle: const Text('По умолчанию роуминг запрещён.'),
                      value: settings.roamingAllowed,
                      onChanged: _busy || !settings.mobileDataAllowed
                          ? null
                          : (value) => unawaited(
                              _run((cloud) => cloud.setRoamingAllowed(value)),
                            ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Только Wi-Fi'),
                      subtitle: const Text(
                        'Запрещает облачные передачи по мобильной сети.',
                      ),
                      value: settings.wifiOnly,
                      onChanged: _busy
                          ? null
                          : (value) => unawaited(
                              _run((cloud) => cloud.setWifiOnly(value)),
                            ),
                    ),
                  ],
                  const SizedBox(height: 8),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _limitController,
                          keyboardType: TextInputType.number,
                          decoration: const InputDecoration(
                            labelText:
                                'Лимит трафика в месяц, МБ (0 — без лимита)',
                            prefixIcon: Icon(Icons.data_usage_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: _busy ? null : () => unawaited(_saveLimit()),
                        child: const Text('Сохранить'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Израсходовано за ${status.usagePeriod}: ${formatBytes(status.usageBytes)}'
                    '${settings != null && settings.monthlyLimitMb > 0 ? ' из ${settings.monthlyLimitMb} МБ' : ''}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: TextField(
                          controller: _relayController,
                          decoration: const InputDecoration(
                            labelText: 'Адрес relay (wss://…)',
                            prefixIcon: Icon(Icons.link_rounded),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton.tonal(
                        onPressed: _busy ? null : () => unawaited(_saveRelay()),
                        child: const Text('Сохранить'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: _busy
                            ? null
                            : () => unawaited(
                                _run((cloud) => cloud.refreshNow()),
                              ),
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Проверить подключение'),
                      ),
                      if (settings?.killSwitch ?? false)
                        FilledButton.tonalIcon(
                          onPressed: _busy
                              ? null
                              : () => unawaited(
                                  _run((cloud) => cloud.resetKillSwitch()),
                                ),
                          icon: const Icon(Icons.lock_open_rounded),
                          label: const Text('Сбросить kill switch'),
                        )
                      else
                        OutlinedButton.icon(
                          onPressed: _busy
                              ? null
                              : () => unawaited(
                                  _run((cloud) => cloud.activateKillSwitch()),
                                ),
                          icon: const Icon(Icons.block_rounded),
                          label: const Text('Kill switch'),
                        ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'Квитанции трафика',
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  if (cloud.cachedReceipts.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('Квитанций пока нет.'),
                    )
                  else
                    for (final receipt in cloud.cachedReceipts.reversed.take(8))
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(
                          Icons.receipt_long_outlined,
                          size: 20,
                        ),
                        title: Text(
                          '${receipt.peerId} · ${receipt.route}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${formatBytes(receipt.bytes)} · ${formatDateTime(receipt.at.toLocal())}',
                        ),
                      ),
                  if (cloud.connectionLog.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      'Журнал подключений',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    for (final line in cloud.connectionLog.reversed.take(6))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 2),
                        child: Text(
                          line,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                  ],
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

  static String _stateLabel(CloudModeState? state) {
    switch (state) {
      case CloudModeState.active:
        return 'Облако активно';
      case CloudModeState.needsConsent:
        return 'Требуется согласие';
      case CloudModeState.killSwitch:
        return 'Kill switch активен';
      case CloudModeState.blocked:
        return 'Ожидание сети';
      case CloudModeState.limitReached:
        return 'Лимит трафика исчерпан';
      case CloudModeState.paused:
        return 'Пауза (экономия заряда)';
      case CloudModeState.error:
        return 'Ошибка облачного режима';
      case CloudModeState.disabled:
      case null:
        return 'Облако выключено';
    }
  }

  static String _routeLabel(CloudRoute route) {
    switch (route) {
      case CloudRoute.lan:
        return 'Выбран локальный маршрут LAN';
      case CloudRoute.cloud:
        return 'Подключение через облако';
      case CloudRoute.none:
        return 'Нет активного маршрута';
    }
  }
}

void _showSnack(BuildContext context, String message) {
  if (!context.mounted) {
    return;
  }
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}
