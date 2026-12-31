/// Раздел «Telegram-мост» LAN Sync v2.0: согласие, конфигурация без секретов,
/// настройка ключей из BIP-39/мастер-секрета, preflight, 5 топиков, очередь и
/// тестовые control/heartbeat (MTProto-транспорт через нативный адаптер).
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import '../../core/database/app_database.dart' show SyncQueueTgRow;
import '../../v2/telegram/telegram_bridge_service.dart';
import '../../v2/telegram/telegram_crypto.dart'
    show TelegramChunker, TelegramDecryptException;
import '../../v2/telegram/telegram_protocol.dart'
    show
        TelegramQuotaExceededException,
        TelegramRateLimiter,
        TelegramTokenBucketException,
        TelegramTopic;
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class TelegramSection extends StatefulWidget {
  const TelegramSection({super.key, required this.services});

  final V2Services services;

  @override
  State<TelegramSection> createState() => _TelegramSectionState();
}

class _TelegramSectionState extends State<TelegramSection> {
  bool _loading = true;
  String? _loadError;
  bool _consent = false;
  TelegramBridgeStatus? _status;
  TelegramPreflightReport? _preflight;
  TelegramConfig? _config;

  final TextEditingController _chatIdController = TextEditingController();
  final TextEditingController _chatTitleController = TextEditingController();
  final TextEditingController _heartbeatController = TextEditingController(
    text: '15',
  );
  final TextEditingController _mnemonicController = TextEditingController();
  final TextEditingController _passphraseController = TextEditingController();
  final TextEditingController _masterSecretController = TextEditingController();
  bool _enabled = true;
  bool _aiChatEnabled = true;
  bool _mnemonicVisible = false;

  bool _consentBusy = false;
  bool _savingConfig = false;
  bool _keysBusy = false;
  bool _preflightBusy = false;
  bool _connectBusy = false;
  bool _topicsBusy = false;
  bool _testBusy = false;
  TelegramTopic? _joiningTopic;
  String? _actionError;

  List<SyncQueueTgRow> _queue = const <SyncQueueTgRow>[];
  bool _queueLoading = true;
  String? _queueError;
  TelegramTransferProgress? _lastProgress;

  StreamSubscription<TelegramBridgeStatus>? _statusSubscription;
  StreamSubscription<List<SyncQueueTgRow>>? _queueSubscription;
  StreamSubscription<TelegramTransferProgress>? _progressSubscription;

  TelegramBridgeService get _telegram => widget.services.telegram;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  @override
  void dispose() {
    _statusSubscription?.cancel();
    _queueSubscription?.cancel();
    _progressSubscription?.cancel();
    _chatIdController.dispose();
    _chatTitleController.dispose();
    _heartbeatController.dispose();
    _mnemonicController.dispose();
    _passphraseController.dispose();
    _masterSecretController.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final consent = await _telegram.hasConsent();
      final config = await _telegram.loadConfig();
      final status = await _telegram.currentStatus();
      final preflight = await _telegram.preflight();
      if (!mounted) {
        return;
      }
      _chatIdController.text = config?.chatId ?? '';
      _chatTitleController.text = config?.chatTitle ?? '';
      _heartbeatController.text = '${config?.controlHeartbeatMinutes ?? 15}';
      setState(() {
        _consent = consent;
        _config = config;
        _status = status;
        _preflight = preflight;
        _enabled = config?.enabled ?? true;
        _aiChatEnabled = config?.aiChatEnabled ?? true;
        _loading = false;
      });
      _statusSubscription ??= _telegram.statusStream.listen((status) {
        if (!mounted) {
          return;
        }
        setState(() => _status = status);
      });
      _queueSubscription ??= _telegram.watchQueue().listen(
        (rows) {
          if (!mounted) {
            return;
          }
          setState(() {
            _queue = rows;
            _queueLoading = false;
            _queueError = null;
          });
        },
        onError: (Object error) {
          if (!mounted) {
            return;
          }
          setState(() {
            _queueLoading = false;
            _queueError = v2ErrorText(error);
          });
        },
      );
      _progressSubscription ??= _telegram.progressStream.listen((progress) {
        if (mounted) {
          setState(() => _lastProgress = progress);
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _loadError = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _refreshStatus({bool preflight = false}) async {
    try {
      final status = await _telegram.currentStatus();
      final report = preflight ? await _telegram.preflight() : _preflight;
      if (!mounted) {
        return;
      }
      setState(() {
        _status = status;
        if (report != null) {
          _preflight = report;
        }
      });
    } catch (_) {
      // Статус обновится по следующему действию или потоку.
    }
  }

  Future<void> _grantConsent() async {
    if (_consentBusy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Дать согласие на Telegram-мост?',
      message:
          'Мост использует пользовательский аккаунт Telegram (MTProto) и '
          'закрытую супергруппу-форум. Действуют суточный лимит 30 ГБ, '
          'FLOOD_WAIT и риск ограничений аккаунта со стороны Telegram. '
          'Контент шифруется E2EE-ключами; без согласия сетевые вызовы '
          'заблокированы.',
      confirmLabel: 'Дать согласие',
      icon: Icons.send_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _consentBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.acceptConsent();
      if (!mounted) {
        return;
      }
      setState(() {
        _consent = true;
        _consentBusy = false;
      });
      await _refreshStatus(preflight: true);
      if (mounted) {
        v2Snack(context, 'Согласие на Telegram-мост подтверждено');
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _consentBusy = false;
          _actionError = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _revokeConsent() async {
    if (_consentBusy) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Отозвать согласие на Telegram-мост?',
      message:
          'Транспорт будет отключён, а сетевые операции Telegram-моста '
          'заблокированы до нового согласия.',
      confirmLabel: 'Отозвать',
      destructive: true,
      icon: Icons.link_off_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _consentBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.revokeConsent();
      if (!mounted) {
        return;
      }
      setState(() {
        _consent = false;
        _consentBusy = false;
      });
      await _refreshStatus(preflight: true);
      if (mounted) {
        v2Snack(context, 'Согласие отозвано');
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _consentBusy = false;
          _actionError = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _saveConfig() async {
    if (_savingConfig) {
      return;
    }
    final chatId = _chatIdController.text.trim();
    if (chatId.isEmpty) {
      v2Snack(context, 'Укажите ID или @username форум-чата');
      return;
    }
    final heartbeat = int.tryParse(_heartbeatController.text.trim());
    if (heartbeat == null || heartbeat < 1 || heartbeat > 1440) {
      v2Snack(context, 'Heartbeat: число от 1 до 1440 минут');
      return;
    }
    setState(() {
      _savingConfig = true;
      _actionError = null;
    });
    try {
      final existing = _config;
      final config = TelegramConfig(
        chatId: chatId,
        chatTitle: _chatTitleController.text.trim(),
        chunkSizeBytes:
            existing?.chunkSizeBytes ?? TelegramChunker.defaultChunkSize,
        dailyLimitBytes:
            existing?.dailyLimitBytes ??
            TelegramRateLimiter.defaultDailyLimitBytes,
        enabled: _enabled,
        aiChatEnabled: _aiChatEnabled,
        controlHeartbeatMinutes: heartbeat,
        topicsVerified: existing?.topicsVerified ?? false,
      );
      await _telegram.saveConfig(config);
      if (!mounted) {
        return;
      }
      setState(() {
        _config = config;
        _savingConfig = false;
      });
      await _refreshStatus(preflight: true);
      if (mounted) {
        v2Snack(context, 'Конфигурация Telegram сохранена');
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _savingConfig = false;
        _actionError = v2ErrorText(error);
      });
    }
  }

  Future<void> _saveMnemonic() async {
    if (_keysBusy) {
      return;
    }
    final phrase = _mnemonicController.text.trim();
    if (phrase.isEmpty) {
      v2Snack(context, 'Введите 24 слова BIP-39');
      return;
    }
    setState(() {
      _keysBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.configureKeysFromMnemonic(
        phrase,
        passphrase: _passphraseController.text,
      );
      if (mounted) {
        v2Snack(context, 'Ключи Telegram настроены из мнемоники');
      }
      await _refreshStatus(preflight: true);
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = v2ErrorText(error));
      }
    } finally {
      _mnemonicController.clear();
      _passphraseController.clear();
      if (mounted) {
        setState(() => _keysBusy = false);
      }
    }
  }

  Future<void> _saveMasterSecret() async {
    if (_keysBusy) {
      return;
    }
    final raw = _masterSecretController.text.trim();
    if (raw.isEmpty) {
      v2Snack(context, 'Введите мастер-секрет');
      return;
    }
    Uint8List bytes;
    try {
      bytes = _parseMasterSecret(raw);
    } on FormatException catch (error) {
      setState(() => _actionError = error.message);
      return;
    }
    setState(() {
      _keysBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.configureKeysFromMasterSecret(bytes);
      if (mounted) {
        v2Snack(context, 'Ключи Telegram настроены из мастер-секрета');
      }
      await _refreshStatus(preflight: true);
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = v2ErrorText(error));
      }
    } finally {
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = 0;
      }
      _masterSecretController.clear();
      if (mounted) {
        setState(() => _keysBusy = false);
      }
    }
  }

  Uint8List _parseMasterSecret(String raw) {
    final compact = raw.replaceAll(RegExp(r'[\s:\-]'), '');
    List<int>? decoded;
    if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(compact) && compact.length.isEven) {
      decoded = <int>[
        for (var i = 0; i < compact.length; i += 2)
          int.parse(compact.substring(i, i + 2), radix: 16),
      ];
    } else {
      try {
        decoded = base64Decode(compact);
      } catch (_) {
        decoded = null;
      }
    }
    if (decoded == null || decoded.length < 16 || decoded.length > 64) {
      throw const FormatException(
        'Мастер-секрет должен быть 16–64 байтами (hex или base64)',
      );
    }
    return Uint8List.fromList(decoded);
  }

  Future<void> _runPreflight() async {
    if (_preflightBusy) {
      return;
    }
    setState(() {
      _preflightBusy = true;
      _actionError = null;
    });
    try {
      final report = await _telegram.preflight();
      if (!mounted) {
        return;
      }
      setState(() {
        _preflight = report;
        _preflightBusy = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _preflightBusy = false;
          _actionError = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _connect() async {
    if (_connectBusy) {
      return;
    }
    if (!_consent) {
      final message = context.tr('Требуется явное согласие на Telegram-мост');
      setState(() => _actionError = message);
      v2Snack(context, message);
      return;
    }
    setState(() {
      _connectBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.connect();
      if (!mounted) {
        return;
      }
      v2Snack(context, 'Транспорт Telegram подключён');
    } on TelegramConsentRequiredException {
      if (mounted) {
        setState(
          () => _actionError = context.tr(
            'Требуется явное согласие на Telegram-мост',
          ),
        );
      }
    } on TelegramSessionMissingException {
      if (mounted) {
        setState(
          () => _actionError = context.tr(
            'MTProto-сессия не сохранена в защищённом хранилище',
          ),
        );
      }
    } on TelegramTransportException catch (error) {
      if (mounted) {
        setState(() => _actionError = error.message);
      }
    } on TelegramFloodWaitException catch (error) {
      if (mounted) {
        setState(
          () => _actionError =
              'FLOOD_WAIT ${error.wait.inSeconds} ${context.tr('с')}',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = v2ErrorText(error));
      }
    } finally {
      if (mounted) {
        setState(() => _connectBusy = false);
      }
      await _refreshStatus(preflight: true);
    }
  }

  Future<void> _disconnect() async {
    if (_connectBusy) {
      return;
    }
    setState(() {
      _connectBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.disconnect();
      if (mounted) {
        v2Snack(context, 'Транспорт Telegram отключён');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = v2ErrorText(error));
      }
    } finally {
      if (mounted) {
        setState(() => _connectBusy = false);
      }
      await _refreshStatus(preflight: true);
    }
  }

  Future<void> _ensureTopics() async {
    if (_topicsBusy) {
      return;
    }
    setState(() {
      _topicsBusy = true;
      _actionError = null;
    });
    try {
      await _telegram.ensureForumTopics();
      if (mounted) {
        v2Snack(context, '5 топиков проверены и созданы');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = _telegramError(context, error));
      }
    } finally {
      if (mounted) {
        setState(() => _topicsBusy = false);
      }
      await _refreshStatus(preflight: true);
    }
  }

  Future<void> _joinTopic(TelegramTopic topic) async {
    if (_joiningTopic != null) {
      return;
    }
    setState(() {
      _joiningTopic = topic;
      _actionError = null;
    });
    try {
      await _telegram.joinTopic(topic);
      if (mounted) {
        v2Snack(context, '${context.tr('Топик подключён')}: ${topic.wireName}');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = _telegramError(context, error));
      }
    } finally {
      if (mounted) {
        setState(() => _joiningTopic = null);
      }
    }
  }

  Future<void> _sendTest({required bool heartbeat}) async {
    if (_testBusy) {
      return;
    }
    setState(() {
      _testBusy = true;
      _actionError = null;
    });
    try {
      final receipt = heartbeat
          ? await _telegram.sendHeartbeat()
          : await _telegram.sendControl(kind: 'ping');
      if (!mounted) {
        return;
      }
      v2Snack(
        context,
        '${heartbeat ? 'Heartbeat' : 'Control'} · '
        '${context.tr('отправлено')} · msg ${receipt.messageId}',
      );
    } catch (error) {
      if (mounted) {
        setState(() => _actionError = _telegramError(context, error));
      }
    } finally {
      if (mounted) {
        setState(() => _testBusy = false);
      }
      await _refreshStatus();
    }
  }

  String _telegramError(BuildContext context, Object error) {
    if (error is TelegramConsentRequiredException) {
      return context.tr('Требуется явное согласие на Telegram-мост');
    }
    if (error is TelegramTransportException) {
      return error.message;
    }
    if (error is TelegramFloodWaitException) {
      return 'FLOOD_WAIT ${error.wait.inSeconds} ${context.tr('с')}';
    }
    if (error is TelegramQuotaExceededException) {
      return context.tr('Превышен суточный лимит Telegram (30 ГБ/сутки)');
    }
    if (error is TelegramTokenBucketException) {
      return context.tr('Локальный rate-limit: повторите позже');
    }
    if (error is TelegramSessionMissingException) {
      return context.tr('MTProto-сессия не сохранена в защищённом хранилище');
    }
    if (error is TelegramDecryptException) {
      return error.message;
    }
    return v2ErrorText(error);
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const V2LoadingState(label: 'Загрузка Telegram-моста…');
    }
    if (_loadError != null) {
      return SingleChildScrollView(
        child: V2ErrorState(
          message: _loadError!,
          onRetry: () => unawaited(_init()),
        ),
      );
    }
    final status = _status;
    final config = _config;
    final preflight = _preflight;
    final connected = status?.connected ?? false;
    final canNetwork = _consent && connected;
    return SingleChildScrollView(
      key: const Key('v2-telegram-scroll'),
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const V2InfoBanner(
            message:
                'Лимит 30 ГБ/сутки, FLOOD_WAIT и риск ограничений аккаунта '
                'Telegram. Мост работает только с явного согласия, контент '
                'шифруется E2EE; ключи и сессия хранятся только в SecretStore.',
            icon: Icons.warning_amber_rounded,
            color: Colors.orange,
          ),
          const SizedBox(height: 10),
          if (_actionError != null) ...<Widget>[
            V2ErrorBanner(message: _actionError!),
            const SizedBox(height: 10),
          ],
          // Согласие.
          V2SectionCard(
            icon: Icons.verified_user_outlined,
            title: 'Согласие',
            children: <Widget>[
              if (_consent) ...<Widget>[
                Row(
                  children: <Widget>[
                    Expanded(
                      child: Text(
                        'Согласие на Telegram-мост получено. Сетевые операции '
                        'разрешены.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ),
                    const SizedBox(width: 8),
                    V2Pill(
                      label: context.tr('Согласие дано'),
                      icon: Icons.check_circle_outline_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    key: const Key('v2-telegram-consent-revoke'),
                    onPressed: _consentBusy
                        ? null
                        : () => unawaited(_revokeConsent()),
                    icon: const Icon(Icons.link_off_rounded, size: 18),
                    label: const Text('Отозвать согласие'),
                  ),
                ),
              ] else ...<Widget>[
                const V2InfoBanner(
                  message:
                      'Требуется явное согласие на Telegram-мост. Без него '
                      'подключение, топики и отправка сообщений заблокированы.',
                  icon: Icons.lock_outline_rounded,
                  color: Colors.orange,
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: FilledButton.icon(
                    key: const Key('v2-telegram-consent-grant'),
                    onPressed: _consentBusy
                        ? null
                        : () => unawaited(_grantConsent()),
                    icon: const Icon(Icons.verified_user_outlined, size: 18),
                    label: const Text('Дать согласие'),
                  ),
                ),
              ],
            ],
          ),
          // Статус и preflight.
          V2SectionCard(
            icon: Icons.hub_outlined,
            title: 'Статус моста',
            trailing: IconButton(
              tooltip: context.tr('Обновить'),
              onPressed: () => unawaited(_refreshStatus(preflight: true)),
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            children: <Widget>[
              if (status != null) ...<Widget>[
                V2TileGrid(
                  minTileWidth: 132,
                  maxColumns: 4,
                  children: <Widget>[
                    V2MetricTile(
                      key: const Key('v2-telegram-status-consent'),
                      icon: status.consentGranted
                          ? Icons.verified_user_outlined
                          : Icons.lock_outline_rounded,
                      label: context.tr('Согласие'),
                      value: status.consentGranted
                          ? context.tr('Дано')
                          : context.tr('Нет'),
                      color: status.consentGranted
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error,
                    ),
                    V2MetricTile(
                      key: const Key('v2-telegram-status-pending'),
                      icon: Icons.queue_rounded,
                      label: context.tr('Очередь'),
                      value: '${status.pendingUploads}',
                      color: status.pendingUploads > 0
                          ? Theme.of(context).colorScheme.tertiary
                          : Theme.of(context).colorScheme.primary,
                    ),
                    V2MetricTile(
                      key: const Key('v2-telegram-status-failed'),
                      icon: Icons.error_outline_rounded,
                      label: context.tr('Ошибки'),
                      value: '${status.failedUploads}',
                      color: status.failedUploads > 0
                          ? Theme.of(context).colorScheme.error
                          : Theme.of(context).colorScheme.primary,
                    ),
                    V2MetricTile(
                      key: const Key('v2-telegram-status-completed'),
                      icon: Icons.task_alt_rounded,
                      label: context.tr('Завершено'),
                      value: '${status.completedUploads}',
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    V2Pill(
                      label: status.consentGranted
                          ? context.tr('Согласие дано')
                          : context.tr('Нет согласия'),
                      icon: status.consentGranted
                          ? Icons.verified_user_outlined
                          : Icons.lock_outline_rounded,
                      color: status.consentGranted
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.error,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Чат')}: '
                          '${status.hasConfig ? context.tr('настроен') : context.tr('не задан')}',
                      icon: Icons.forum_outlined,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Ключи')}: '
                          '${status.keysConfigured ? context.tr('готовы') : context.tr('не настроены')}',
                      icon: Icons.key_rounded,
                      color: status.keysConfigured
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Сессия MTProto')}: '
                          '${status.sessionAvailable ? context.tr('есть') : context.tr('нет')}',
                      icon: Icons.badge_outlined,
                    ),
                    V2Pill(
                      label: status.connected
                          ? context.tr('Подключено')
                          : context.tr('Не подключено'),
                      icon: status.connected
                          ? Icons.wifi_rounded
                          : Icons.wifi_off_rounded,
                      color: status.connected
                          ? Theme.of(context).colorScheme.primary
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Топики')}: '
                          '${status.topicsVerified ? context.tr('проверены') : context.tr('не проверены')}',
                      icon: Icons.topic_outlined,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Очередь')}: ${status.pendingUploads}',
                      icon: Icons.queue_rounded,
                    ),
                    V2Pill(
                      label: '${context.tr('Ошибки')}: ${status.failedUploads}',
                      icon: Icons.error_outline_rounded,
                    ),
                    V2Pill(
                      label:
                          '${context.tr('Завершено')}: ${status.completedUploads}',
                      icon: Icons.task_alt_rounded,
                    ),
                  ],
                ),
                if (status.lastError != null &&
                    status.lastError!.trim().isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  Text(
                    '${context.tr('Последняя ошибка')}: ${status.lastError}',
                    style: Theme.of(context).textTheme.bodySmall
                        ?.copyWith(color: Theme.of(context).colorScheme.error),
                  ),
                ],
              ],
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('v2-telegram-preflight'),
                    onPressed: _preflightBusy
                        ? null
                        : () => unawaited(_runPreflight()),
                    icon: _preflightBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined, size: 18),
                    label: const Text('Preflight'),
                  ),
                  FilledButton.icon(
                    key: const Key('v2-telegram-connect'),
                    onPressed: (!_consent || _connectBusy)
                        ? null
                        : () => unawaited(_connect()),
                    icon: _connectBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.link_rounded, size: 18),
                    label: const Text('Подключить'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('v2-telegram-disconnect'),
                    onPressed: _connectBusy
                        ? null
                        : () => unawaited(_disconnect()),
                    icon: const Icon(Icons.link_off_rounded, size: 18),
                    label: const Text('Отключить'),
                  ),
                ],
              ),
              if (!_consent)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'Кнопка «Подключить» станет доступна после явного согласия.',
                  ),
                ),
              if (preflight != null) ...<Widget>[
                const SizedBox(height: 10),
                const V2SubHeader(
                  title: 'Preflight',
                  icon: Icons.checklist_rounded,
                ),
                Wrap(
                  key: const Key('v2-telegram-preflight-result'),
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    _checkPill(context, context.tr('Ready'), preflight.ready),
                    _checkPill(
                      context,
                      context.tr('Согласие'),
                      preflight.consentGranted,
                    ),
                    _checkPill(
                      context,
                      context.tr('Конфиг'),
                      preflight.configValid,
                    ),
                    _checkPill(
                      context,
                      context.tr('Ключи'),
                      preflight.keysAvailable,
                    ),
                    _checkPill(
                      context,
                      context.tr('Сессия'),
                      preflight.sessionAvailable,
                    ),
                    _checkPill(
                      context,
                      context.tr('Соединение'),
                      preflight.connected,
                    ),
                    _checkPill(
                      context,
                      context.tr('Топики'),
                      preflight.topicsVerified,
                    ),
                    _checkPill(
                      context,
                      context.tr('Чанк'),
                      preflight.chunkSizeValid,
                    ),
                    _checkPill(
                      context,
                      context.tr('Лимит'),
                      preflight.dailyLimitValid,
                    ),
                  ],
                ),
                if (preflight.issues.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 6),
                  for (final issue in preflight.issues)
                    Text(
                      '• $issue',
                      style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                ],
              ],
            ],
          ),
          // Конфигурация.
          V2SectionCard(
            icon: Icons.tune_rounded,
            title: 'Конфигурация чата',
            subtitle: 'Несекретные параметры в KV (ID чата, лимиты, heartbeat)',
            children: <Widget>[
              TextField(
                key: const Key('v2-telegram-chat-id'),
                controller: _chatIdController,
                enabled: !_savingConfig,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('ID или @username форум-чата'),
                  hintText: '-1001234567890',
                  prefixIcon: const Icon(Icons.forum_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('v2-telegram-chat-title'),
                controller: _chatTitleController,
                enabled: !_savingConfig,
                decoration: InputDecoration(
                  labelText: context.tr('Название чата'),
                  prefixIcon: const Icon(Icons.label_outline_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('v2-telegram-heartbeat-minutes'),
                controller: _heartbeatController,
                enabled: !_savingConfig,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: context.tr('Heartbeat, минут (1–1440)'),
                  prefixIcon: const Icon(Icons.monitor_heart_outlined),
                ),
              ),
              const SizedBox(height: 4),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Мост включён'),
                value: _enabled,
                onChanged: _savingConfig
                    ? null
                    : (value) => setState(() => _enabled = value),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('AI-чат в топике #ai_chat'),
                value: _aiChatEnabled,
                onChanged: _savingConfig
                    ? null
                    : (value) => setState(() => _aiChatEnabled = value),
              ),
              if (config != null) ...<Widget>[
                const SizedBox(height: 4),
                V2MetaRow(
                  label: context.tr('Размер чанка'),
                  value: v2FormatBytes(config.chunkSizeBytes),
                ),
                V2MetaRow(
                  label: context.tr('Суточный лимит'),
                  value: v2FormatBytes(config.dailyLimitBytes),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    key: const Key('v2-telegram-save-config'),
                    onPressed: _savingConfig
                        ? null
                        : () => unawaited(_saveConfig()),
                    icon: _savingConfig
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: const Text('Сохранить конфигурацию'),
                  ),
                ],
              ),
            ],
          ),
          // Ключи.
          V2SectionCard(
            icon: Icons.key_rounded,
            title: 'Ключи E2EE',
            subtitle:
                'Мнемоника BIP-39 или мастер-секрет → HKDF → ключи топиков',
            children: <Widget>[
              const V2InfoBanner(
                message:
                    'Мнемоника и мастер-секрет не сохраняются в БД/KV и не '
                    'логируются. Поля очищаются сразу после настройки; ключи '
                    'хранятся только в SecretStore.',
                icon: Icons.lock_outline_rounded,
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('v2-telegram-mnemonic'),
                controller: _mnemonicController,
                enabled: !_keysBusy,
                obscureText: !_mnemonicVisible,
                autocorrect: false,
                enableSuggestions: false,
                minLines: _mnemonicVisible ? 2 : 1,
                maxLines: _mnemonicVisible ? 4 : 1,
                decoration: InputDecoration(
                  labelText: context.tr('Мнемоника BIP-39 (24 слова)'),
                  hintText: context.tr('24 слова через пробел'),
                  prefixIcon: const Icon(Icons.password_rounded),
                  suffixIcon: IconButton(
                    tooltip: _mnemonicVisible
                        ? context.tr('Скрыть мнемонику')
                        : context.tr('Показать мнемонику'),
                    onPressed: _keysBusy
                        ? null
                        : () => setState(
                            () => _mnemonicVisible = !_mnemonicVisible,
                          ),
                    icon: Icon(
                      _mnemonicVisible
                          ? Icons.visibility_off_outlined
                          : Icons.visibility_outlined,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('v2-telegram-passphrase'),
                controller: _passphraseController,
                enabled: !_keysBusy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('Парольная фраза (необязательно)'),
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const Key('v2-telegram-save-mnemonic'),
                  onPressed: _keysBusy
                      ? null
                      : () => unawaited(_saveMnemonic()),
                  icon: const Icon(Icons.key_rounded, size: 18),
                  label: const Text('Настроить ключи из мнемоники'),
                ),
              ),
              const Divider(height: 24),
              TextField(
                key: const Key('v2-telegram-master-secret'),
                controller: _masterSecretController,
                enabled: !_keysBusy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  labelText: context.tr('Мастер-секрет (hex или base64)'),
                  hintText: context.tr('16–64 байта'),
                  prefixIcon: const Icon(Icons.vpn_key_outlined),
                ),
              ),
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton.tonalIcon(
                  key: const Key('v2-telegram-save-master'),
                  onPressed: _keysBusy
                      ? null
                      : () => unawaited(_saveMasterSecret()),
                  icon: const Icon(Icons.vpn_key_rounded, size: 18),
                  label: const Text('Настроить из мастер-секрета'),
                ),
              ),
            ],
          ),
          // Топики.
          V2SectionCard(
            icon: Icons.topic_outlined,
            title: '5 топиков форум-чата',
            subtitle: 'Закрытая супергруппа-форум с E2EE-контентом',
            children: <Widget>[
              for (final topic in TelegramTopic.values)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(
                    children: <Widget>[
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Text(
                              topic.wireName,
                              style: Theme.of(context).textTheme.bodyMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            Text(
                              _topicDescription(context, topic),
                              style: Theme.of(context).textTheme.bodySmall
                                  ?.copyWith(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton(
                        key: Key('v2-telegram-join-${topic.name}'),
                        onPressed: (!canNetwork || _joiningTopic != null)
                            ? null
                            : () => unawaited(_joinTopic(topic)),
                        child: _joiningTopic == topic
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text('Join'),
                      ),
                    ],
                  ),
                ),
              const SizedBox(height: 4),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.tonalIcon(
                    key: const Key('v2-telegram-ensure-topics'),
                    onPressed: (!canNetwork || _topicsBusy)
                        ? null
                        : () => unawaited(_ensureTopics()),
                    icon: _topicsBusy
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(
                            Icons.playlist_add_check_rounded,
                            size: 18,
                          ),
                    label: const Text('Проверить и создать 5 топиков'),
                  ),
                ],
              ),
              if (!canNetwork)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    _consent
                        ? 'Топики доступны после подключения транспорта.'
                        : 'Требуется согласие и подключение транспорта.',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
          // Тестовые отправки.
          V2SectionCard(
            icon: Icons.wifi_tethering_rounded,
            title: 'Проверка связи',
            subtitle: 'Тестовые зашифрованные пакеты в #control',
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('v2-telegram-heartbeat'),
                    onPressed: (!canNetwork || _testBusy)
                        ? null
                        : () => unawaited(_sendTest(heartbeat: true)),
                    icon: const Icon(Icons.monitor_heart_outlined, size: 18),
                    label: const Text('Тест heartbeat'),
                  ),
                  OutlinedButton.icon(
                    key: const Key('v2-telegram-control'),
                    onPressed: (!canNetwork || _testBusy)
                        ? null
                        : () => unawaited(_sendTest(heartbeat: false)),
                    icon: const Icon(Icons.settings_remote_outlined, size: 18),
                    label: const Text('Тест control'),
                  ),
                ],
              ),
              if (!canNetwork)
                const Padding(
                  padding: EdgeInsets.only(top: 6),
                  child: Text(
                    'Тестовая отправка доступна после согласия и подключения.',
                  ),
                ),
            ],
          ),
          // Очередь.
          V2SectionCard(
            icon: Icons.queue_rounded,
            title: 'Очередь sync_queue_tg',
            subtitle:
                'PENDING / UPLOADING / COMPLETED / FAILED с retry и ошибками',
            children: <Widget>[
              if (_lastProgress != null) ...<Widget>[
                V2InfoBanner(
                  message:
                      '${_lastProgress!.topic} · '
                      '${_lastProgress!.chunkIndex + 1}/${_lastProgress!.totalChunks} · '
                      '${_lastProgress!.status} · '
                      '${v2FormatBytes(_lastProgress!.bytes)}'
                      '${_lastProgress!.error == null || _lastProgress!.error!.isEmpty ? '' : ' · ${_lastProgress!.error}'}',
                  icon: Icons.sync_rounded,
                ),
                const SizedBox(height: 8),
              ],
              if (_queueLoading)
                const V2LoadingState(label: 'Загрузка очереди…')
              else if (_queueError != null)
                V2ErrorBanner(message: _queueError!)
              else if (_queue.isEmpty)
                const V2EmptyState(
                  icon: Icons.inbox_outlined,
                  title: 'Очередь пуста',
                  subtitle:
                      'Здесь появятся чанки, поставленные в очередь для '
                      'загрузки в Telegram.',
                )
              else
                for (final row in _queue.take(30))
                  Container(
                    key: Key('v2-telegram-queue-${row.id}'),
                    margin: const EdgeInsets.only(bottom: 8),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(context)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.30),
                      borderRadius: BorderRadius.circular(
                        V2Style.of(context).controlRadius,
                      ),
                      border: Border.all(
                        color: Theme.of(context).colorScheme.outlineVariant
                            .withValues(alpha: 0.32),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 6,
                          runSpacing: 4,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: <Widget>[
                            Text(
                              row.topic,
                              style: Theme.of(context).textTheme.labelMedium
                                  ?.copyWith(fontWeight: FontWeight.w700),
                            ),
                            V2Pill(
                              label: row.status,
                              icon: switch (row.status) {
                                'COMPLETED' =>
                                  Icons.check_circle_outline_rounded,
                                'FAILED' => Icons.error_outline_rounded,
                                _ => Icons.sync_rounded,
                              },
                              color: switch (row.status) {
                                'COMPLETED' => Theme.of(
                                  context,
                                ).colorScheme.primary,
                                'FAILED' => Theme.of(context).colorScheme.error,
                                _ => Theme.of(context).colorScheme.tertiary,
                              },
                            ),
                            V2Pill(
                              label:
                                  '${context.tr('чанк')} ${row.chunkIndex + 1}/${row.totalChunks}',
                            ),
                            V2Pill(
                              label:
                                  '${context.tr('попыток')}: ${row.retryCount}',
                            ),
                          ],
                        ),
                        if (row.status == 'UPLOADING' &&
                            row.totalChunks > 0) ...<Widget>[
                          const SizedBox(height: 6),
                          LinearProgressIndicator(
                            value: ((row.chunkIndex + 1) / row.totalChunks)
                                .clamp(0.0, 1.0),
                            minHeight: 5,
                          ),
                        ],
                        const SizedBox(height: 4),
                        Text(
                          '${row.assetId ?? '—'} · ${v2FormatBytes(row.byteSize)}'
                          '${row.lastError == null || row.lastError!.isEmpty ? '' : ' · ${row.lastError}'}',
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurfaceVariant,
                              ),
                        ),
                      ],
                    ),
                  ),
            ],
          ),
        ],
      ),
    );
  }
}

Widget _checkPill(BuildContext context, String label, bool ok) {
  return V2Pill(
    label: '$label: ${ok ? context.tr('да') : context.tr('нет')}',
    icon: ok ? Icons.check_circle_outline_rounded : Icons.cancel_outlined,
    color: ok
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).colorScheme.error,
  );
}

String _topicDescription(BuildContext context, TelegramTopic topic) {
  switch (topic) {
    case TelegramTopic.inboxMedia:
      return context.tr('Входящие медиа и чанки файлов');
    case TelegramTopic.indexSync:
      return context.tr('Снапшоты индекса БД и векторов');
    case TelegramTopic.onDemand:
      return context.tr('Заказы оригиналов по требованию');
    case TelegramTopic.control:
      return context.tr('Heartbeat, статусы и команды');
    case TelegramTopic.aiChat:
      return context.tr('Входящие и исходящие сообщения AI-чата');
  }
}
