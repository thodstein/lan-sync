/// Раздел «AI-центр и провайдеры» LAN Sync v2.0.
///
/// Управляет провайдерами [AiRouterEngine] (ключи только в SecretStore),
/// fallback-цепочкой, локальными моделями и Privacy Gate.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/database/app_database.dart' show PrivacyAuditEntry;
import '../../v2/ai/ai_router_engine.dart';
import '../../v2/ai/privacy_gate.dart';
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class AiCenterSection extends StatefulWidget {
  const AiCenterSection({
    super.key,
    required this.services,
    this.initialTab = 0,
    this.downloaderFactory,
  });

  final V2Services services;

  /// Начальная вкладка: 0 — провайдеры, 1 — локальные модели, 2 — Privacy Gate.
  final int initialTab;

  /// Фабрика загрузчика моделей (по умолчанию [HttpModelDownloader]).
  final ModelArtifactDownloader Function()? downloaderFactory;

  @override
  State<AiCenterSection> createState() => _AiCenterSectionState();
}

class _AiCenterSectionState extends State<AiCenterSection> {
  static const String _modelUrlsKvKey = 'v2_local_model_urls_v1';

  late int _tab;

  // Провайдеры.
  List<AiProviderConfig> _providers = const <AiProviderConfig>[];
  String? _activeProviderId;
  bool _providersLoading = true;
  String? _providersError;
  final Set<String> _pinging = <String>{};

  // Privacy Gate.
  PrivacyGateConfig? _privacyConfig;
  bool _cloudConsent = false;
  bool _telegramConsent = false;
  bool _privacyLoading = true;
  String? _privacyError;
  bool _privacySaving = false;
  List<PrivacyAuditEntry> _auditEntries = const <PrivacyAuditEntry>[];
  final TextEditingController _sensitiveDirsController =
      TextEditingController();

  // Локальные модели.
  List<DiscoveredLocalServer> _discoveredServers =
      const <DiscoveredLocalServer>[];
  bool _discovering = false;
  String? _discoveryError;
  String? _downloadingModelId;
  String? _downloadErrorModelId;
  ModelDownloadProgress? _downloadProgress;
  String? _downloadError;
  ModelArtifactDownloader? _downloader;
  final Set<String> _addingDiscovered = <String>{};
  final Map<String, String> _modelUrls = <String, String>{};
  bool _localCheckDone = false;

  AiRouterEngine get _router => widget.services.aiRouter;

  @override
  void initState() {
    super.initState();
    _tab = widget.initialTab.clamp(0, 2);
    unawaited(_loadModelUrls());
    unawaited(_loadProviders());
    unawaited(_loadPrivacy());
  }

  // -------------------------------------------------------------------------
  // URL загрузки локальных моделей (KV, без секретов)
  // -------------------------------------------------------------------------

  Future<void> _loadModelUrls() async {
    try {
      final raw = await widget.services.db.getKv(_modelUrlsKvKey);
      final loaded = <String, String>{};
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final entry in decoded.entries) {
            final key = '${entry.key}'.trim();
            final value = '${entry.value}'.trim();
            if (key.isNotEmpty && value.isNotEmpty) {
              loaded[key] = value;
            }
          }
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _modelUrls
          ..clear()
          ..addAll(loaded);
      });
    } catch (_) {
      // Повреждённый KV с URL не ломает раздел: используются URL каталога.
    }
  }

  Future<void> _persistModelUrls() async {
    await widget.services.db.setKv(_modelUrlsKvKey, jsonEncode(_modelUrls));
  }

  String _resolvedModelUrl(LocalModelInfo model) {
    final custom = _modelUrls[model.id]?.trim() ?? '';
    if (custom.isNotEmpty) {
      return custom;
    }
    return model.downloadUrl?.trim() ?? '';
  }

  Future<void> _editModelUrl(LocalModelInfo model) async {
    final initial = _modelUrls[model.id] ?? model.downloadUrl ?? '';
    final result = await showDialog<_ModelUrlEditResult>(
      context: context,
      builder: (_) =>
          _ModelUrlDialog(modelName: model.displayName, initialUrl: initial),
    );
    if (result == null || !mounted) {
      return;
    }
    final url = result.url.trim();
    setState(() {
      if (url.isEmpty) {
        _modelUrls.remove(model.id);
      } else {
        _modelUrls[model.id] = url;
      }
    });
    try {
      await _persistModelUrls();
      if (mounted) {
        v2Snack(
          context,
          url.isEmpty ? 'URL загрузки сброшен' : 'URL загрузки модели сохранён',
        );
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось сохранить URL')}: ${v2ErrorText(error)}',
        );
      }
    }
  }

  @override
  void dispose() {
    _sensitiveDirsController.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Провайдеры
  // -------------------------------------------------------------------------

  Future<void> _loadProviders() async {
    if (mounted) {
      setState(() {
        _providersLoading = true;
        _providersError = null;
      });
    }
    try {
      final providers = await _router.listProviders();
      final active = await _router.activeProviderId();
      if (!mounted) {
        return;
      }
      setState(() {
        _providers = providers;
        _activeProviderId = active;
        _providersLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _providersLoading = false;
        _providersError = v2ErrorText(error);
      });
    }
  }

  Future<void> _openProviderEditor(AiProviderConfig? provider) async {
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) =>
          _ProviderEditorDialog(services: widget.services, provider: provider),
    );
    if (saved == true && mounted) {
      await _loadProviders();
      if (!mounted) {
        return;
      }
      v2Snack(
        context,
        provider == null ? 'Провайдер добавлен' : 'Провайдер обновлён',
      );
    }
  }

  Future<void> _deleteProvider(AiProviderConfig provider) async {
    final confirmed = await v2Confirm(
      context,
      title: 'Удалить провайдера?',
      message:
          'Провайдер «${provider.name}» и связанный с ним API-ключ будут '
          'удалены без возможности восстановления.',
      confirmLabel: 'Удалить',
      destructive: true,
      icon: Icons.delete_outline_rounded,
    );
    if (!confirmed || !mounted) {
      return;
    }
    try {
      await _router.deleteProvider(provider.id);
      if (_activeProviderId == provider.id) {
        await _router.setActiveProvider(null);
      }
      await _loadProviders();
      if (mounted) {
        v2Snack(context, 'Провайдер удалён');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось удалить провайдера')}: ${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _toggleProviderEnabled(
    AiProviderConfig provider,
    bool enabled,
  ) async {
    try {
      await _router.upsertProvider(provider.copyWith(enabled: enabled));
      await _loadProviders();
    } catch (error) {
      if (!mounted) {
        return;
      }
      v2Snack(
        context,
        '${context.tr('Не удалось изменить провайдера')}: ${v2ErrorText(error)}',
      );
      await _loadProviders();
    }
  }

  Future<void> _setActiveProvider(AiProviderConfig provider) async {
    try {
      final next = _activeProviderId == provider.id ? null : provider.id;
      await _router.setActiveProvider(next);
      if (!mounted) {
        return;
      }
      setState(() => _activeProviderId = next);
      v2Snack(
        context,
        next == null
            ? context.tr('Активный провайдер сброшен')
            : '${context.tr('Активный провайдер')}: ${provider.name}',
      );
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось выбрать провайдера')}: ${v2ErrorText(error)}',
        );
      }
    }
  }

  Future<void> _pingProvider(AiProviderConfig provider) async {
    if (_pinging.contains(provider.id)) {
      return;
    }
    setState(() => _pinging.add(provider.id));
    try {
      final health = await _router.checkProviderHealth(provider.id);
      await _loadProviders();
      if (!mounted) {
        return;
      }
      final label = _healthLabel(context, health.status);
      final latency = health.latencyMs == null
          ? ''
          : ' · ${health.latencyMs} ${context.tr('мс')}';
      final details = health.message == null || health.message!.trim().isEmpty
          ? ''
          : ' · ${health.message}';
      v2Snack(context, '${provider.name}: $label$latency$details');
    } catch (error) {
      await _loadProviders();
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Ошибка проверки')} ${provider.name}: ${v2ErrorText(error)}',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _pinging.remove(provider.id));
      }
    }
  }

  Future<void> _onReorderProviders(int oldIndex, int newIndex) async {
    final next = List<AiProviderConfig>.of(_providers);
    if (oldIndex < 0 || oldIndex >= next.length) {
      return;
    }
    final moved = next.removeAt(oldIndex);
    next.insert(newIndex.clamp(0, next.length), moved);
    setState(() => _providers = next);
    try {
      await _router.reorderProviders(
        next.map((provider) => provider.id).toList(growable: false),
      );
      await _loadProviders();
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось изменить порядок')}: ${v2ErrorText(error)}',
        );
      }
      await _loadProviders();
    }
  }

  Future<void> _discoverLocalServers() async {
    if (_discovering) {
      return;
    }
    setState(() {
      _discovering = true;
      _discoveryError = null;
      _localCheckDone = false;
    });
    try {
      final servers = await _router.discoverLocalProviders();
      if (!mounted) {
        return;
      }
      setState(() {
        _discoveredServers = servers;
        _discovering = false;
        _localCheckDone = true;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _discovering = false;
        _discoveryError = v2ErrorText(error);
        _localCheckDone = true;
      });
    }
  }

  Future<void> _addDiscoveredServer(DiscoveredLocalServer server) async {
    final key = '${server.kind.name}:${server.endpoint}';
    if (_addingDiscovered.contains(key)) {
      return;
    }
    setState(() => _addingDiscovered.add(key));
    try {
      final model = server.models.isEmpty
          ? server.kind.defaultModelId
          : server.models.first.name;
      await _router.upsertProvider(
        AiProviderConfig(
          id: '',
          kind: server.kind,
          name: '${_kindLabel(context, server.kind)} · ${server.endpoint}',
          endpoint: server.endpoint,
          modelId: model,
          privacyLevel: AiPrivacyLevel.strictLocal,
          priority: 100,
          enabled: true,
        ),
      );
      await _loadProviders();
      if (mounted) {
        v2Snack(context, 'Локальный провайдер добавлен');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось добавить провайдера')}: ${v2ErrorText(error)}',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _addingDiscovered.remove(key));
      }
    }
  }

  // -------------------------------------------------------------------------
  // Privacy Gate
  // -------------------------------------------------------------------------

  Future<void> _loadPrivacy() async {
    if (mounted) {
      setState(() {
        _privacyLoading = true;
        _privacyError = null;
      });
    }
    try {
      final config = await widget.services.privacyGate.loadConfig();
      final cloud = await widget.services.privacyGate.cloudConsentGranted();
      final telegram = await widget.services.privacyGate
          .telegramConsentGranted();
      final audit = await widget.services.privacyGate.recentAudit(limit: 8);
      if (!mounted) {
        return;
      }
      _sensitiveDirsController.text = config.sensitiveDirectories.join(', ');
      setState(() {
        _privacyConfig = config;
        _cloudConsent = cloud;
        _telegramConsent = telegram;
        _auditEntries = audit;
        _privacyLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _privacyLoading = false;
        _privacyError = v2ErrorText(error);
      });
    }
  }

  void _updatePrivacyDraft(PrivacyGateConfig next) {
    setState(() => _privacyConfig = next);
  }

  Future<void> _savePrivacy() async {
    final current = _privacyConfig;
    if (current == null || _privacySaving) {
      return;
    }
    final dirs = _sensitiveDirsController.text
        .split(RegExp(r'[,\n;]'))
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
    setState(() => _privacySaving = true);
    try {
      await widget.services.privacyGate.saveConfig(
        current.copyWith(sensitiveDirectories: dirs),
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _privacyConfig = current.copyWith(sensitiveDirectories: dirs);
        _privacySaving = false;
        _privacyError = null;
      });
      v2Snack(context, 'Настройки Privacy Gate сохранены');
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _privacySaving = false;
        _privacyError = v2ErrorText(error);
      });
    }
  }

  Future<void> _setCloudConsent(bool granted) async {
    if (granted) {
      final ok = await v2Confirm(
        context,
        title: 'Разрешить облачные AI-запросы?',
        message:
            'Тексты и изображения смогут отправляться облачным AI-провайдерам '
            'с учётом Privacy Gate. Данные покидают устройство.',
        confirmLabel: 'Разрешить',
        icon: Icons.cloud_outlined,
      );
      if (!ok || !mounted) {
        return;
      }
    }
    try {
      await widget.services.privacyGate.setCloudConsent(granted);
      if (mounted) {
        setState(() => _cloudConsent = granted);
      }
    } catch (error) {
      if (mounted) {
        v2Snack(context, v2ErrorText(error));
      }
    }
  }

  Future<void> _setTelegramConsent(bool granted) async {
    if (granted) {
      final ok = await v2Confirm(
        context,
        title: 'Разрешить Telegram-ботов?',
        message:
            'Запросы к Telegram-ботам передаются через Telegram. Убедитесь, '
            'что вы понимаете риски для приватности.',
        confirmLabel: 'Разрешить',
        icon: Icons.send_rounded,
      );
      if (!ok || !mounted) {
        return;
      }
    }
    try {
      await widget.services.privacyGate.setTelegramConsent(granted);
      if (mounted) {
        setState(() => _telegramConsent = granted);
      }
    } catch (error) {
      if (mounted) {
        v2Snack(context, v2ErrorText(error));
      }
    }
  }

  // -------------------------------------------------------------------------
  // Локальные модели
  // -------------------------------------------------------------------------

  Future<void> _downloadModel(LocalModelInfo model) async {
    if (_downloadingModelId != null) {
      return;
    }
    final url = _resolvedModelUrl(model);
    if (url.isEmpty) {
      setState(() {
        _downloadError = 'URL загрузки не указан — нажмите «Указать URL»';
        _downloadErrorModelId = model.id;
      });
      v2Snack(context, context.tr('URL загрузки не указан — укажите ссылку'));
      return;
    }
    setState(() {
      _downloadingModelId = model.id;
      _downloadProgress = null;
      _downloadError = null;
      _downloadErrorModelId = null;
    });
    final downloader =
        widget.downloaderFactory?.call() ?? HttpModelDownloader();
    _downloader = downloader;
    try {
      final base = await getApplicationSupportDirectory();
      final modelsDir = Directory(p.join(base.path, 'models'));
      await modelsDir.create(recursive: true);
      final destination = p.join(modelsDir.path, '${model.id}.gguf');
      await for (final progress in downloader.download(
        model,
        destinationPath: destination,
        urlOverride: url,
      )) {
        if (!mounted) {
          return;
        }
        setState(() => _downloadProgress = progress);
      }
      if (mounted) {
        setState(() {
          _downloadError = null;
          _downloadErrorModelId = null;
        });
        v2Snack(context, 'Модель загружена: ${model.displayName}');
      }
    } on ModelDownloadException catch (error) {
      if (mounted) {
        setState(() {
          _downloadError = error.code == 'cancelled'
              ? 'Загрузка отменена'
              : error.message;
          _downloadErrorModelId = model.id;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _downloadError = v2ErrorText(error);
          _downloadErrorModelId = model.id;
        });
      }
    } finally {
      _downloader = null;
      if (mounted) {
        setState(() => _downloadingModelId = null);
      }
    }
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: <Widget>[
              ChoiceChip(
                key: const Key('v2-ai-tab-providers'),
                avatar: const Icon(Icons.hub_outlined, size: 17),
                label: const Text('Провайдеры'),
                selected: _tab == 0,
                onSelected: (_) => setState(() => _tab = 0),
              ),
              ChoiceChip(
                key: const Key('v2-ai-tab-models'),
                avatar: const Icon(Icons.memory_rounded, size: 17),
                label: const Text('Локальные модели'),
                selected: _tab == 1,
                onSelected: (_) => setState(() => _tab = 1),
              ),
              ChoiceChip(
                key: const Key('v2-ai-tab-privacy'),
                avatar: const Icon(Icons.shield_outlined, size: 17),
                label: const Text('Privacy Gate'),
                selected: _tab == 2,
                onSelected: (_) => setState(() => _tab = 2),
              ),
            ],
          ),
        ),
        Expanded(
          child: switch (_tab) {
            0 => _buildProvidersTab(context),
            1 => _buildLocalModelsTab(context),
            _ => _buildPrivacyTab(context),
          },
        ),
      ],
    );
  }

  // --- Провайдеры ---------------------------------------------------------

  Widget _buildProvidersTab(BuildContext context) {
    if (_providersLoading && _providers.isEmpty) {
      return const V2LoadingState(label: 'Загрузка провайдеров…');
    }
    if (_providersError != null && _providers.isEmpty) {
      return SingleChildScrollView(
        child: V2ErrorState(
          message: _providersError!,
          onRetry: () => unawaited(_loadProviders()),
        ),
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_providersError != null) ...<Widget>[
            V2ErrorBanner(
              message: _providersError!,
              onRetry: () => unawaited(_loadProviders()),
            ),
            const SizedBox(height: 10),
          ],
          const V2InfoBanner(
            message:
                'API-ключи хранятся только в защищённом хранилище и никогда '
                'не показываются повторно. Каждый запрос проходит Privacy Gate.',
            icon: Icons.lock_outline_rounded,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              FilledButton.icon(
                key: const Key('v2-ai-add-provider'),
                onPressed: () => unawaited(_openProviderEditor(null)),
                icon: const Icon(Icons.add_rounded),
                label: const Text('Добавить провайдера'),
              ),
              OutlinedButton.icon(
                onPressed: _providersLoading
                    ? null
                    : () => unawaited(_loadProviders()),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Обновить'),
              ),
              OutlinedButton.icon(
                key: const Key('v2-ai-discover'),
                onPressed: _discovering
                    ? null
                    : () => unawaited(_discoverLocalServers()),
                icon: _discovering
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.radar_rounded, size: 18),
                label: const Text('Найти Ollama / LM Studio'),
              ),
            ],
          ),
          const SizedBox(height: 14),
          if (_discoveryError != null) ...<Widget>[
            V2ErrorBanner(message: _discoveryError!),
            const SizedBox(height: 10),
          ],
          if (_discoveredServers.isNotEmpty) ...<Widget>[
            _buildDiscoveredServers(context),
            const SizedBox(height: 12),
          ],
          const V2SubHeader(
            title: 'Fallback Chain',
            icon: Icons.swap_vert_rounded,
          ),
          Text(
            'Порядок сверху вниз задаёт приоритет: при ошибке или лимите '
            'запрос уходит к следующему включённому провайдеру.',
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          if (_providers.isEmpty)
            V2EmptyState(
              icon: Icons.hub_outlined,
              title: 'Провайдеры не добавлены',
              subtitle:
                  'Добавьте облачный провайдер (Gemini, Groq, OpenRouter…) '
                  'или локальный сервер Ollama / LM Studio.',
              actionLabel: 'Добавить провайдера',
              onAction: () => unawaited(_openProviderEditor(null)),
            )
          else
            ReorderableListView.builder(
              key: const Key('v2-fallback-list'),
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              buildDefaultDragHandles: false,
              itemCount: _providers.length,
              onReorderItem: (oldIndex, newIndex) =>
                  unawaited(_onReorderProviders(oldIndex, newIndex)),
              itemBuilder: (context, index) {
                final provider = _providers[index];
                return _buildProviderTile(context, provider, index);
              },
            ),
        ],
      ),
    );
  }

  Widget _buildDiscoveredServers(BuildContext context) {
    final theme = Theme.of(context);
    return V2SectionCard(
      icon: Icons.radar_rounded,
      title: 'Найденные локальные серверы',
      subtitle: 'Ollama 127.0.0.1:11434 и LM Studio 127.0.0.1:1234',
      children: <Widget>[
        for (final server in _discoveredServers)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      _kindLabel(context, server.kind),
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    V2Pill(
                      label: server.reachable
                          ? context.tr('Доступен')
                          : context.tr('Недоступен'),
                      icon: server.reachable
                          ? Icons.check_circle_outline_rounded
                          : Icons.cancel_outlined,
                      color: server.reachable
                          ? theme.colorScheme.primary
                          : theme.colorScheme.error,
                    ),
                    if (server.latencyMs != null)
                      V2Pill(label: '${server.latencyMs} ${context.tr('мс')}'),
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  server.endpoint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (server.reachable) ...<Widget>[
                  const SizedBox(height: 4),
                  Text(
                    server.models.isEmpty
                        ? context.tr('Модели не найдены')
                        : '${context.tr('Модели')}: '
                              '${server.models.take(6).map((m) => m.name).join(', ')}',
                    style: theme.textTheme.bodySmall,
                  ),
                  const SizedBox(height: 6),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      key: Key('v2-ai-add-discovered-${server.kind.name}'),
                      onPressed:
                          _addingDiscovered.contains(
                            '${server.kind.name}:${server.endpoint}',
                          )
                          ? null
                          : () => unawaited(_addDiscoveredServer(server)),
                      icon: const Icon(Icons.add_rounded, size: 18),
                      label: const Text('Добавить как провайдера'),
                    ),
                  ),
                ] else if (server.error != null &&
                    server.error!.trim().isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${context.tr('Ошибка')}: ${server.error}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildProviderTile(
    BuildContext context,
    AiProviderConfig provider,
    int index,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final active = _activeProviderId == provider.id;
    final health = AiHealthStatusX.tryParse(provider.lastStatus);
    final pinging = _pinging.contains(provider.id);
    final statusColor = switch (health) {
      AiHealthStatus.ok => scheme.primary,
      AiHealthStatus.degraded => scheme.tertiary,
      AiHealthStatus.down || AiHealthStatus.blocked => scheme.error,
      _ => scheme.onSurfaceVariant,
    };
    return V2SectionCard(
      key: ValueKey<String>('v2-provider-${provider.id}'),
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            ReorderableDragStartListener(
              index: index,
              child: Semantics(
                label: context.tr('Перетащите для изменения приоритета'),
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(0, 4, 6, 8),
                  child: Icon(
                    Icons.drag_indicator_rounded,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        provider.name,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (active)
                        V2Pill(
                          label: context.tr('Активный'),
                          icon: Icons.star_rounded,
                          color: scheme.primary,
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${_kindLabel(context, provider.kind)} · '
                    '${provider.resolvedModelId}',
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (provider.kind.isTelegram)
                    Text(
                      provider.normalizedBotUsername == null
                          ? context.tr('@username не указан')
                          : '@${provider.normalizedBotUsername}',
                      style: theme.textTheme.bodySmall,
                    )
                  else if (provider.effectiveEndpoint.trim().isNotEmpty)
                    Text(
                      provider.effectiveEndpoint,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              key: Key('v2-provider-active-${provider.id}'),
              tooltip: active
                  ? context.tr('Сбросить активного провайдера')
                  : context.tr('Сделать активным'),
              onPressed: () => unawaited(_setActiveProvider(provider)),
              icon: Icon(
                active ? Icons.star_rounded : Icons.star_border_rounded,
                color: active ? scheme.primary : scheme.onSurfaceVariant,
              ),
            ),
            Switch(
              key: Key('v2-provider-enabled-${provider.id}'),
              value: provider.enabled,
              onChanged: (value) =>
                  unawaited(_toggleProviderEnabled(provider, value)),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: provider.privacyLevel.wireName,
              icon: Icons.shield_outlined,
            ),
            V2Pill(
              label: provider.hasApiKeyReference
                  ? context.tr('Ключ сохранён')
                  : context.tr('Ключ не задан'),
              icon: provider.hasApiKeyReference
                  ? Icons.key_rounded
                  : Icons.key_off_outlined,
              color: provider.hasApiKeyReference
                  ? scheme.primary
                  : scheme.onSurfaceVariant,
            ),
            if (provider.kind.requiresApiKey && !provider.hasApiKeyReference)
              V2Pill(
                label: context.tr('Нужен ключ'),
                icon: Icons.warning_amber_rounded,
                color: scheme.error,
              ),
            V2Pill(
              label: _healthLabel(context, health),
              icon: switch (health) {
                AiHealthStatus.ok => Icons.check_circle_outline_rounded,
                AiHealthStatus.degraded => Icons.network_ping_rounded,
                AiHealthStatus.down ||
                AiHealthStatus.blocked => Icons.error_outline_rounded,
                _ => Icons.help_outline_rounded,
              },
              color: statusColor,
            ),
            if (provider.lastLatencyMs != null)
              V2Pill(
                label: '${provider.lastLatencyMs} ${context.tr('мс')}',
                icon: Icons.speed_rounded,
              ),
            if (provider.supportsVision)
              V2Pill(
                label: context.tr('Видит изображения'),
                icon: Icons.image_outlined,
              ),
            if (provider.lastCheckedAtMs != null &&
                provider.lastCheckedAtMs! > 0)
              V2Pill(
                label: v2FormatDateTime(
                  DateTime.fromMillisecondsSinceEpoch(
                    provider.lastCheckedAtMs!,
                  ),
                ),
                icon: Icons.schedule_rounded,
              ),
          ],
        ),
        if (provider.lastError != null &&
            provider.lastError!.trim().isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            '${context.tr('Последняя ошибка')}: ${provider.lastError}',
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        const SizedBox(height: 6),
        Wrap(
          spacing: 4,
          runSpacing: 4,
          children: <Widget>[
            TextButton.icon(
              key: Key('v2-provider-ping-${provider.id}'),
              onPressed: pinging
                  ? null
                  : () => unawaited(_pingProvider(provider)),
              icon: pinging
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.network_ping_rounded, size: 17),
              label: const Text('Пинг'),
            ),
            TextButton.icon(
              key: Key('v2-provider-edit-${provider.id}'),
              onPressed: () => unawaited(_openProviderEditor(provider)),
              icon: const Icon(Icons.edit_outlined, size: 17),
              label: const Text('Изменить'),
            ),
            TextButton.icon(
              key: Key('v2-provider-delete-${provider.id}'),
              onPressed: () => unawaited(_deleteProvider(provider)),
              icon: const Icon(Icons.delete_outline_rounded, size: 17),
              label: const Text('Удалить'),
              style: TextButton.styleFrom(foregroundColor: scheme.error),
            ),
          ],
        ),
      ],
    );
  }

  // --- Локальные модели ---------------------------------------------------

  Widget _buildLocalModelsTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final manager = _router.localModels;
    final budget = widget.services.isAndroid
        ? const HardwareBudget.android()
        : const HardwareBudget.windowsTarget();
    final recommendations = manager.recommend(budget: budget, limit: 4);
    final catalog = LocalModelCatalog.forPlatform(
      android: widget.services.isAndroid,
    );
    final recommendedIds = recommendations.map((item) => item.model.id).toSet();
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          V2SectionCard(
            icon: Icons.developer_board_rounded,
            title: 'Бюджет оборудования',
            subtitle: widget.services.isAndroid
                ? 'Целевое Android-устройство ARM64'
                : 'Целевой ПК: 6 ГБ VRAM, 32 ГБ RAM, NVMe SSD',
            children: <Widget>[
              V2MetaRow(
                label: context.tr('VRAM'),
                value:
                    '${v2FormatBytes(budget.vramBytes)} '
                    '(${context.tr('рабочий бюджет')} '
                    '${v2FormatBytes(budget.effectiveVramBytes)})',
              ),
              V2MetaRow(
                label: context.tr('RAM'),
                value: v2FormatBytes(budget.ramBytes),
              ),
              V2MetaRow(
                label: context.tr('NVMe свободно'),
                value: v2FormatBytes(budget.nvmeFreeBytes),
              ),
              const SizedBox(height: 6),
              const V2InfoBanner(
                message:
                    'Модели Q4_K_M рассчитаны на гибрид 6 ГБ VRAM + 32 ГБ RAM + '
                    'NVMe mmap. При нехватке VRAM часть слоёв выгружается на CPU '
                    'без OOM.',
                icon: Icons.memory_rounded,
              ),
            ],
          ),
          V2SubHeader(
            title: 'Рекомендованные модели',
            icon: Icons.recommend_rounded,
          ),
          if (recommendations.isEmpty)
            const V2InfoBanner(
              message: 'Для текущего бюджета нет подходящих моделей.',
              icon: Icons.warning_amber_rounded,
            )
          else
            for (final rec in recommendations)
              _buildModelCard(context, rec.model, rec.fit, recommended: true),
          const SizedBox(height: 4),
          const V2SubHeader(
            title: 'Каталог локальных моделей',
            icon: Icons.view_list_outlined,
          ),
          if (catalog.any((model) => !recommendedIds.contains(model.id)))
            for (final model in catalog.where(
              (model) => !recommendedIds.contains(model.id),
            ))
              _buildModelCard(
                context,
                model,
                manager.checkFit(model, budget: budget),
                recommended: false,
              )
          else
            const V2InfoBanner(
              message: 'Все модели каталога уже показаны в рекомендациях.',
              icon: Icons.info_outline_rounded,
            ),
          const SizedBox(height: 8),
          V2SectionCard(
            icon: Icons.radar_rounded,
            title: 'Локальные серверы',
            subtitle: 'Автообнаружение Ollama 127.0.0.1:11434 и LM Studio 127.0.0.1:1234',
            children: <Widget>[
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  KeyedSubtree(
                    key: const Key('v2-ai-discover-models'),
                    child: FilledButton.tonalIcon(
                      key: const Key('v2-ai-check-local-servers'),
                      onPressed: _discovering
                          ? null
                          : () => unawaited(_discoverLocalServers()),
                      icon: _discovering
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.radar_rounded, size: 18),
                      label: const Text('Проверить Ollama / LM Studio'),
                    ),
                  ),
                ],
              ),
              if (_discoveryError != null) ...<Widget>[
                const SizedBox(height: 8),
                V2ErrorBanner(message: _discoveryError!),
              ],
              if (_localCheckDone && _discovering == false) ...<Widget>[
                const SizedBox(height: 8),
                Container(
                  key: const Key('v2-ai-local-check-result'),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainerHighest.withValues(
                      alpha: 0.32,
                    ),
                    borderRadius: BorderRadius.circular(
                      V2Style.of(context).controlRadius,
                    ),
                    border: Border.all(
                      color: scheme.outlineVariant.withValues(alpha: 0.3),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _discoveredServers.isEmpty
                            ? context.tr(
                                'Локальные серверы Ollama и LM Studio не найдены',
                              )
                            : '${context.tr('Найдено серверов')}: '
                                  '${_discoveredServers.length} · '
                                  '${context.tr('Доступно')}: '
                                  '${_discoveredServers.where((s) => s.reachable).length}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (_discoveredServers.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 8),
                        for (final server in _discoveredServers)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 6),
                            child: Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: <Widget>[
                                Text(
                                  '${_kindLabel(context, server.kind)} · '
                                  '${server.endpoint}',
                                  style: theme.textTheme.bodySmall,
                                ),
                                V2Pill(
                                  label: server.reachable
                                      ? context.tr('Доступен')
                                      : context.tr('Недоступен'),
                                  icon: server.reachable
                                      ? Icons.check_circle_outline_rounded
                                      : Icons.cancel_outlined,
                                  color: server.reachable
                                      ? scheme.primary
                                      : scheme.error,
                                ),
                                if (server.latencyMs != null)
                                  V2Pill(
                                    label:
                                        '${server.latencyMs} ${context.tr('мс')}',
                                  ),
                                if (server.reachable)
                                  V2Pill(
                                    label: server.models.isEmpty
                                        ? context.tr('Модели не найдены')
                                        : '${context.tr('Модели')}: '
                                              '${server.models.length}',
                                  ),
                                if (server.reachable)
                                  TextButton(
                                    onPressed: () =>
                                        unawaited(_addDiscoveredServer(server)),
                                    child: const Text('Добавить'),
                                  ),
                                if (!server.reachable &&
                                    server.error != null &&
                                    server.error!.trim().isNotEmpty)
                                  Text(
                                    server.error!,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: scheme.error,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildModelCard(
    BuildContext context,
    LocalModelInfo model,
    LocalModelFit fit, {
    required bool recommended,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final modeLabel = _runModeLabel(context, fit.mode);
    final modeColor = switch (fit.mode) {
      LocalModelRunMode.gpu => scheme.primary,
      LocalModelRunMode.partialOffload => scheme.tertiary,
      LocalModelRunMode.cpu => scheme.secondary,
      LocalModelRunMode.impossible => scheme.error,
    };
    final downloading = _downloadingModelId == model.id;
    final customUrl = _modelUrls[model.id]?.trim() ?? '';
    final resolvedUrl = _resolvedModelUrl(model);
    final hasUrl = resolvedUrl.isNotEmpty;
    final hasCustomUrl = customUrl.isNotEmpty;
    return V2SectionCard(
      key: ValueKey<String>('v2-model-${model.id}'),
      padding: const EdgeInsets.all(12),
      children: <Widget>[
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      Text(
                        model.displayName,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      if (recommended)
                        V2Pill(
                          label: context.tr('Рекомендуется'),
                          icon: Icons.recommend_rounded,
                          color: scheme.primary,
                        ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${model.family} · ${model.quantization} · '
                    '${model.parametersBillions} B · '
                    '${context.tr('контекст')} ${model.contextLength}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            if (model.supportsVision)
              Icon(
                Icons.image_outlined,
                size: 18,
                color: scheme.onSurfaceVariant,
                semanticLabel: context.tr('Видит изображения'),
              ),
          ],
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: modeLabel,
              icon: switch (fit.mode) {
                LocalModelRunMode.gpu => Icons.bolt_rounded,
                LocalModelRunMode.partialOffload => Icons.tune_rounded,
                LocalModelRunMode.cpu => Icons.memory_rounded,
                LocalModelRunMode.impossible => Icons.block_rounded,
              },
              color: modeColor,
            ),
            V2Pill(
              label:
                  '${context.tr('Файл')}: ${v2FormatBytes(model.fileSizeBytes)}',
              icon: Icons.sd_storage_outlined,
            ),
            V2Pill(
              label: 'VRAM ${v2FormatBytes(model.vramBytes)}',
              icon: Icons.videocam_outlined,
            ),
            V2Pill(
              label: 'RAM ${v2FormatBytes(model.ramBytes)}',
              icon: Icons.memory_rounded,
            ),
            if (model.supportsVision)
              V2Pill(
                label: context.tr('Видит изображения'),
                icon: Icons.image_outlined,
              ),
          ],
        ),
        if (fit.mode == LocalModelRunMode.impossible ||
            fit.mode == LocalModelRunMode.partialOffload) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            _fitHint(context, fit),
            style: theme.textTheme.bodySmall?.copyWith(
              color: fit.fits ? scheme.onSurfaceVariant : scheme.error,
            ),
          ),
        ],
        if (fit.recommendedQuantization != model.quantization) ...<Widget>[
          const SizedBox(height: 4),
          Text(
            '${context.tr('Рекомендуемое квантование')}: '
            '${fit.recommendedQuantization}',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 8),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest.withValues(alpha: 0.30),
            borderRadius: BorderRadius.circular(
              V2Style.of(context).controlRadius,
            ),
            border: Border.all(
              color: scheme.outlineVariant.withValues(alpha: 0.3),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Icon(
                    hasUrl ? Icons.link_rounded : Icons.link_off_rounded,
                    size: 17,
                    color: hasUrl ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      hasUrl
                          ? resolvedUrl
                          : context.tr('URL загрузки не указан'),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: hasUrl
                            ? scheme.onSurface
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
              if (hasCustomUrl) ...<Widget>[
                const SizedBox(height: 3),
                Text(
                  context.tr('Пользовательский URL сохранён в KV'),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: Key('v2-model-url-${model.id}'),
                    onPressed: _downloadingModelId == null
                        ? () => unawaited(_editModelUrl(model))
                        : null,
                    icon: const Icon(
                      Icons.edit_location_alt_outlined,
                      size: 17,
                    ),
                    label: Text(
                      hasUrl
                          ? context.tr('Изменить URL')
                          : context.tr('Указать URL'),
                    ),
                  ),
                  if (hasCustomUrl)
                    TextButton(
                      key: Key('v2-model-url-clear-${model.id}'),
                      onPressed: _downloadingModelId == null
                          ? () => unawaited(_clearModelUrl(model))
                          : null,
                      child: const Text('Сбросить URL'),
                    ),
                ],
              ),
            ],
          ),
        ),
        if (hasUrl || downloading) ...<Widget>[
          const SizedBox(height: 8),
          if (downloading) ...<Widget>[
            LinearProgressIndicator(
              value: _downloadProgress?.fraction,
              minHeight: 6,
            ),
            const SizedBox(height: 4),
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _downloadProgress?.percent == null
                        ? context.tr('Загрузка модели…')
                        : '${context.tr('Загрузка модели')}: '
                              '${_downloadProgress!.percent}% · '
                              '${v2FormatBytes(_downloadProgress!.receivedBytes)}',
                    style: theme.textTheme.bodySmall,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  key: const Key('v2-model-download-cancel'),
                  onPressed: () => _downloader?.cancel(),
                  child: const Text('Отменить'),
                ),
              ],
            ),
          ] else
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: Key('v2-model-download-${model.id}'),
                onPressed: _downloadingModelId == null
                    ? () => unawaited(_downloadModel(model))
                    : null,
                icon: const Icon(Icons.download_rounded, size: 18),
                label: const Text('Скачать модель'),
              ),
            ),
          if (_downloadError != null && _downloadErrorModelId == model.id)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                _downloadError!,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ),
        ] else ...<Widget>[
          const SizedBox(height: 6),
          Text(
            context.tr(
              'URL загрузки не задан — нажмите «Указать URL» и вставьте '
              'прямую ссылку на GGUF-файл.',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }

  Future<void> _clearModelUrl(LocalModelInfo model) async {
    if (_downloadingModelId != null) {
      return;
    }
    setState(() => _modelUrls.remove(model.id));
    try {
      await _persistModelUrls();
      if (mounted) {
        v2Snack(context, 'URL загрузки сброшен');
      }
    } catch (error) {
      if (mounted) {
        v2Snack(
          context,
          '${context.tr('Не удалось сохранить URL')}: ${v2ErrorText(error)}',
        );
      }
    }
  }

  // --- Privacy Gate -------------------------------------------------------

  Widget _buildPrivacyTab(BuildContext context) {
    if (_privacyLoading && _privacyConfig == null) {
      return const V2LoadingState(label: 'Загрузка Privacy Gate…');
    }
    if (_privacyError != null && _privacyConfig == null) {
      return SingleChildScrollView(
        child: V2ErrorState(
          message: _privacyError!,
          onRetry: () => unawaited(_loadPrivacy()),
        ),
      );
    }
    final config = _privacyConfig;
    if (config == null) {
      return const V2LoadingState(label: 'Загрузка Privacy Gate…');
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_privacyError != null) ...<Widget>[
            V2ErrorBanner(
              message: _privacyError!,
              onRetry: () => unawaited(_loadPrivacy()),
            ),
            const SizedBox(height: 10),
          ],
          const V2SubHeader(
            title: 'Матрица Privacy Gate',
            icon: Icons.grid_view_rounded,
          ),
          for (final row in PrivacyGateMatrix.rows)
            V2SectionCard(
              key: Key('v2-privacy-matrix-${row.level.wireName}'),
              padding: const EdgeInsets.all(12),
              children: <Widget>[
                Wrap(
                  spacing: 6,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    Text(
                      row.level.wireName,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    V2Pill(label: _privacyLevelLabel(context, row.level)),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: <Widget>[
                    V2Pill(
                      label: row.cloudAllowed
                          ? context.tr('Облако разрешено')
                          : context.tr('Облако запрещено'),
                      icon: row.cloudAllowed
                          ? Icons.cloud_done_outlined
                          : Icons.cloud_off_outlined,
                      color: row.cloudAllowed ? scheme.primary : scheme.error,
                    ),
                    V2Pill(
                      label: row.telegramAllowed
                          ? context.tr('Telegram-боты разрешены')
                          : context.tr('Telegram-боты запрещены'),
                      icon: row.telegramAllowed
                          ? Icons.send_rounded
                          : Icons.block_rounded,
                      color: row.telegramAllowed
                          ? scheme.primary
                          : scheme.error,
                    ),
                    V2Pill(
                      label: row.localAllowed
                          ? context.tr('Локальные модели разрешены')
                          : context.tr('Локальные модели запрещены'),
                      icon: Icons.computer_rounded,
                    ),
                    if (row.requiresCloudConsent)
                      V2Pill(
                        label: context.tr('Нужно согласие на облако'),
                        icon: Icons.verified_user_outlined,
                        color: scheme.tertiary,
                      ),
                    if (row.requiresExplicitAction)
                      V2Pill(
                        label: context.tr('Нужно явное действие'),
                        icon: Icons.touch_app_outlined,
                        color: scheme.error,
                      ),
                  ],
                ),
                const SizedBox(height: 6),
                Text(
                  _privacyMaskingText(context, row.level),
                  style: theme.textTheme.bodySmall,
                ),
                const SizedBox(height: 2),
                Text(
                  _privacyUsageText(context, row.level),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          const SizedBox(height: 4),
          V2SectionCard(
            icon: Icons.shield_outlined,
            title: 'Настройки Privacy Gate',
            subtitle: 'Применяются ко всем исходящим AI-запросам',
            children: <Widget>[
              Text(
                context.tr('Уровень по умолчанию'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  for (final level in AiPrivacyLevel.values)
                    ChoiceChip(
                      key: Key('v2-privacy-level-${level.name}'),
                      label: Text(_privacyLevelLabel(context, level)),
                      selected: config.defaultLevel == level,
                      onSelected: (_) => _updatePrivacyDraft(
                        config.copyWith(defaultLevel: level),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Облачные провайдеры включены'),
                value: config.cloudEnabled,
                onChanged: (value) =>
                    _updatePrivacyDraft(config.copyWith(cloudEnabled: value)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Telegram-боты разрешены'),
                value: config.telegramBotsAllowed,
                onChanged: (value) => _updatePrivacyDraft(
                  config.copyWith(telegramBotsAllowed: value),
                ),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Маскировать персональные данные'),
                value: config.maskPii,
                onChanged: (value) =>
                    _updatePrivacyDraft(config.copyWith(maskPii: value)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Вести журнал аудита'),
                value: config.auditEnabled,
                onChanged: (value) =>
                    _updatePrivacyDraft(config.copyWith(auditEnabled: value)),
              ),
              const SizedBox(height: 8),
              V2Dropdown<int>(
                key: const Key('v2-privacy-max-side'),
                value:
                    <int>[512, 1024, 1536, 2048].contains(config.maxImageSide)
                    ? config.maxImageSide
                    : 1024,
                label: context.tr('Максимальная сторона изображения, px'),
                items: const <(int, String)>[
                  (512, '512 px'),
                  (1024, '1024 px'),
                  (1536, '1536 px'),
                  (2048, '2048 px'),
                ],
                onChanged: (value) =>
                    _updatePrivacyDraft(config.copyWith(maxImageSide: value)),
              ),
              const SizedBox(height: 10),
              TextField(
                key: const Key('v2-privacy-dirs'),
                controller: _sensitiveDirsController,
                decoration: InputDecoration(
                  labelText: context.tr('Чувствительные папки (через запятую)'),
                  hintText: context.tr('Документы, Личное, Семья'),
                  prefixIcon: const Icon(Icons.folder_off_outlined),
                ),
              ),
              const SizedBox(height: 10),
              SwitchListTile(
                key: const Key('v2-privacy-consent-cloud'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Согласие на облачные AI-запросы'),
                subtitle: Text(
                  _cloudConsent
                      ? context.tr('Согласие дано')
                      : context.tr('Согласие не дано'),
                ),
                value: _cloudConsent,
                onChanged: (value) => unawaited(_setCloudConsent(value)),
              ),
              SwitchListTile(
                key: const Key('v2-privacy-consent-telegram'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Согласие на Telegram-ботов'),
                subtitle: Text(
                  _telegramConsent
                      ? context.tr('Согласие дано')
                      : context.tr('Согласие не дано'),
                ),
                value: _telegramConsent,
                onChanged: (value) => unawaited(_setTelegramConsent(value)),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  FilledButton.icon(
                    key: const Key('v2-privacy-save'),
                    onPressed: _privacySaving
                        ? null
                        : () => unawaited(_savePrivacy()),
                    icon: _privacySaving
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: const Text('Сохранить настройки'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _privacySaving
                        ? null
                        : () => unawaited(_loadPrivacy()),
                    icon: const Icon(Icons.refresh_rounded, size: 18),
                    label: const Text('Обновить'),
                  ),
                ],
              ),
            ],
          ),
          V2SectionCard(
            icon: Icons.receipt_long_outlined,
            title: 'Журнал аудита',
            subtitle: 'Последние проверки Privacy Gate (без секретов)',
            trailing: IconButton(
              tooltip: context.tr('Обновить'),
              onPressed: () => unawaited(_loadPrivacy()),
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            children: <Widget>[
              if (_auditEntries.isEmpty)
                Text(
                  'Записей пока нет',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                )
              else
                for (final entry in _auditEntries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Wrap(
                          spacing: 6,
                          runSpacing: 2,
                          children: <Widget>[
                            Text(
                              v2FormatDateTime(
                                DateTime.fromMillisecondsSinceEpoch(
                                  entry.timestampMs,
                                ),
                              ),
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                            V2Pill(
                              label: entry.decision,
                              color: entry.decision == 'ALLOW'
                                  ? scheme.primary
                                  : (entry.decision == 'DENY'
                                        ? scheme.error
                                        : scheme.tertiary),
                            ),
                            Text(
                              entry.action,
                              style: theme.textTheme.labelSmall,
                            ),
                            if (entry.providerId != null &&
                                entry.providerId!.isNotEmpty)
                              Text(
                                entry.providerId!,
                                style: theme.textTheme.labelSmall?.copyWith(
                                  color: scheme.onSurfaceVariant,
                                ),
                              ),
                          ],
                        ),
                        if (entry.reason.isNotEmpty)
                          Text(
                            entry.reason,
                            style: theme.textTheme.bodySmall,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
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

// ---------------------------------------------------------------------------
// Редактор провайдера
// ---------------------------------------------------------------------------

class _ProviderEditorDialog extends StatefulWidget {
  const _ProviderEditorDialog({required this.services, this.provider});

  final V2Services services;
  final AiProviderConfig? provider;

  @override
  State<_ProviderEditorDialog> createState() => _ProviderEditorDialogState();
}

class _ProviderEditorDialogState extends State<_ProviderEditorDialog> {
  late AiProviderKind _kind;
  late AiPrivacyLevel _privacyLevel;
  late bool _supportsVision;
  late bool _enabled;
  late int _rateLimit;
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _endpointController = TextEditingController();
  final TextEditingController _modelController = TextEditingController();
  final TextEditingController _botController = TextEditingController();
  final TextEditingController _apiKeyController = TextEditingController();
  final TextEditingController _rateLimitController = TextEditingController();
  bool _saving = false;
  bool _deletingKey = false;
  String? _error;

  bool get _isEditing => widget.provider != null;

  @override
  void initState() {
    super.initState();
    final provider = widget.provider;
    _kind = provider?.kind ?? AiProviderKind.gemini;
    _privacyLevel = provider?.privacyLevel ?? AiPrivacyLevel.sanitizedCloud;
    _supportsVision = provider?.supportsVision ?? false;
    _enabled = provider?.enabled ?? true;
    _rateLimit = provider?.rateLimitPerMinute ?? 15;
    _nameController.text = provider?.name ?? '';
    _endpointController.text = provider?.endpoint ?? '';
    _modelController.text = provider?.modelId ?? '';
    _botController.text = provider?.botUsername ?? '';
    _rateLimitController.text = '$_rateLimit';
  }

  @override
  void dispose() {
    _nameController.dispose();
    _endpointController.dispose();
    _modelController.dispose();
    _botController.dispose();
    _apiKeyController.dispose();
    _rateLimitController.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) {
      return;
    }
    final provider = widget.provider;
    final isTelegram = _kind.isTelegram;
    final bot = _botController.text.trim().replaceFirst(RegExp(r'^@'), '');
    final key = _apiKeyController.text.trim();
    if (isTelegram && bot.isEmpty) {
      setState(() => _error = 'Укажите @username Telegram-бота');
      return;
    }
    final hasExistingKey = provider?.hasApiKeyReference ?? false;
    if (_kind.requiresApiKey && key.isEmpty && !hasExistingKey) {
      setState(() => _error = 'Введите API-ключ');
      return;
    }
    final parsedLimit = int.tryParse(_rateLimitController.text.trim());
    if (parsedLimit == null || parsedLimit < 1 || parsedLimit > 600) {
      setState(() => _error = 'Лимит запросов: число от 1 до 600');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final name = _nameController.text.trim().isEmpty
          ? _kindLabel(context, _kind)
          : _nameController.text.trim();
      final config = AiProviderConfig(
        id: provider?.id ?? '',
        kind: _kind,
        name: name,
        endpoint: _endpointController.text.trim().isEmpty
            ? null
            : _endpointController.text.trim(),
        botUsername: isTelegram ? bot : null,
        modelId: _modelController.text.trim().isEmpty
            ? null
            : _modelController.text.trim(),
        supportsVision: _supportsVision,
        privacyLevel: _privacyLevel,
        priority: provider?.priority ?? 100,
        rateLimitPerMinute: parsedLimit,
        enabled: _enabled,
        timeout: provider?.timeout ?? const Duration(seconds: 60),
      );
      await widget.services.aiRouter.upsertProvider(
        config,
        apiKey: key.isEmpty ? null : key,
      );
      _apiKeyController.clear();
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = v2ErrorText(error);
      });
    }
  }

  Future<void> _deleteKey() async {
    final provider = widget.provider;
    if (provider == null || _deletingKey) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Удалить API-ключ?',
      message:
          'Сохранённый ключ провайдера «${provider.name}» будет удалён из '
          'защищённого хранилища.',
      confirmLabel: 'Удалить ключ',
      destructive: true,
      icon: Icons.key_off_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() => _deletingKey = true);
    try {
      await widget.services.aiRouter.deleteProviderApiKey(provider.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(true);
    } catch (error) {
      if (mounted) {
        setState(() {
          _deletingKey = false;
          _error = v2ErrorText(error);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider;
    final hasExistingKey = provider?.hasApiKeyReference ?? false;
    final isTelegram = _kind.isTelegram;
    final models = AiModelDefaults.modelsFor(_kind);
    return V2FormDialog(
      title: _isEditing ? 'Изменить провайдера' : 'Новый AI-провайдер',
      icon: Icons.hub_outlined,
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).maybePop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const Key('v2-provider-save'),
          onPressed: _saving ? null : () => unawaited(_save()),
          icon: _saving
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.save_outlined, size: 18),
          label: const Text('Сохранить'),
        ),
      ],
      children: <Widget>[
        if (_error != null) ...<Widget>[
          V2ErrorBanner(message: _error!),
          const SizedBox(height: 10),
        ],
        V2Dropdown<AiProviderKind>(
          key: const Key('v2-provider-kind'),
          value: _kind,
          label: context.tr('Тип провайдера'),
          items: <(AiProviderKind, String)>[
            for (final kind in AiProviderKind.values)
              (kind, _kindLabel(context, kind)),
          ],
          onChanged: _saving
              ? null
              : (next) {
                  setState(() {
                    _kind = next;
                    _error = null;
                    if (next.isTelegram) {
                      _modelController.clear();
                    }
                  });
                },
        ),
        const SizedBox(height: 10),
        TextField(
          key: const Key('v2-provider-name'),
          controller: _nameController,
          enabled: !_saving,
          decoration: InputDecoration(
            labelText: context.tr('Название'),
            hintText: _kindLabel(context, _kind),
            prefixIcon: const Icon(Icons.label_outline_rounded),
          ),
        ),
        const SizedBox(height: 10),
        if (isTelegram) ...<Widget>[
          TextField(
            key: const Key('v2-provider-bot'),
            controller: _botController,
            enabled: !_saving,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: context.tr('@username Telegram-бота'),
              hintText: '@my_ai_bot',
              prefixIcon: const Icon(Icons.alternate_email_rounded),
            ),
          ),
          const SizedBox(height: 8),
          const V2InfoBanner(
            message:
                'Бот привязывается по @username. Ответы читаются через '
                'Telegram-транспорт; запросы проходят Privacy Gate и требуют '
                'согласия на Telegram-ботов.',
            icon: Icons.smart_toy_outlined,
          ),
        ] else ...<Widget>[
          TextField(
            key: const Key('v2-provider-endpoint'),
            controller: _endpointController,
            enabled: !_saving,
            keyboardType: TextInputType.url,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: context.tr('Endpoint (URL)'),
              hintText: _kind.defaultEndpoint.isEmpty
                  ? 'https://…'
                  : _kind.defaultEndpoint,
              prefixIcon: const Icon(Icons.link_rounded),
            ),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const Key('v2-provider-model'),
            controller: _modelController,
            enabled: !_saving,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: context.tr('Модель'),
              hintText: _kind.defaultModelId,
              prefixIcon: const Icon(Icons.model_training_outlined),
            ),
          ),
          if (models.length > 1) ...<Widget>[
            const SizedBox(height: 6),
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final model in models)
                  ActionChip(
                    label: Text(model),
                    onPressed: _saving
                        ? null
                        : () => setState(() => _modelController.text = model),
                  ),
              ],
            ),
          ],
        ],
        const SizedBox(height: 10),
        if (!isTelegram) ...<Widget>[
          TextField(
            key: const Key('v2-provider-key'),
            controller: _apiKeyController,
            enabled: !_saving,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: _isEditing
                  ? context.tr('API-ключ (пусто — не менять)')
                  : context.tr('API-ключ'),
              hintText: hasExistingKey
                  ? context.tr('Ключ уже сохранён')
                  : (_kind.requiresApiKey
                        ? context.tr('Введите ключ API')
                        : context.tr('Необязательно')),
              helperText: hasExistingKey
                  ? context.tr('Ключ хранится в защищённом хранилище')
                  : context.tr(
                      'Ключ не показывается повторно и не пишется в БД',
                    ),
              prefixIcon: const Icon(Icons.vpn_key_outlined),
            ),
          ),
          if (hasExistingKey) ...<Widget>[
            const SizedBox(height: 4),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('v2-provider-delete-key'),
                onPressed: _deletingKey ? null : () => unawaited(_deleteKey()),
                icon: const Icon(Icons.key_off_outlined, size: 18),
                label: const Text('Удалить сохранённый ключ'),
                style: TextButton.styleFrom(
                  foregroundColor: Theme.of(context).colorScheme.error,
                ),
              ),
            ),
          ],
        ],
        const SizedBox(height: 10),
        V2Dropdown<AiPrivacyLevel>(
          key: const Key('v2-provider-privacy'),
          value: _privacyLevel,
          label: context.tr('Уровень приватности'),
          items: <(AiPrivacyLevel, String)>[
            for (final level in AiPrivacyLevel.values)
              (
                level,
                '${level.wireName} · ${_privacyLevelLabel(context, level)}',
              ),
          ],
          onChanged: _saving
              ? null
              : (next) => setState(() => _privacyLevel = next),
        ),
        const SizedBox(height: 10),
        TextField(
          controller: _rateLimitController,
          enabled: !_saving,
          keyboardType: TextInputType.number,
          decoration: InputDecoration(
            labelText: context.tr('Лимит запросов в минуту'),
            prefixIcon: const Icon(Icons.speed_rounded),
          ),
        ),
        const SizedBox(height: 4),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Поддержка изображений (vision)'),
          value: _supportsVision,
          onChanged: _saving
              ? null
              : (value) => setState(() => _supportsVision = value),
        ),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: const Text('Провайдер включён'),
          value: _enabled,
          onChanged: _saving
              ? null
              : (value) => setState(() => _enabled = value),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Локализованные подписи
// ---------------------------------------------------------------------------

String _kindLabel(BuildContext context, AiProviderKind kind) {
  switch (kind) {
    case AiProviderKind.gemini:
      return 'Google Gemini';
    case AiProviderKind.groq:
      return 'Groq';
    case AiProviderKind.cerebras:
      return 'Cerebras';
    case AiProviderKind.openRouter:
      return 'OpenRouter';
    case AiProviderKind.cloudflareWorkersAi:
      return 'Cloudflare Workers AI';
    case AiProviderKind.sambaNova:
      return 'SambaNova';
    case AiProviderKind.nvidiaNim:
      return 'NVIDIA NIM';
    case AiProviderKind.ovhCloud:
      return 'OVHcloud AI Endpoints';
    case AiProviderKind.customOpenAi:
      return 'Custom OpenAI-Compatible';
    case AiProviderKind.mistralRs:
      return 'mistral.rs';
    case AiProviderKind.llamaCpp:
      return 'llama.cpp';
    case AiProviderKind.ollama:
      return 'Ollama';
    case AiProviderKind.lmStudio:
      return 'LM Studio';
    case AiProviderKind.telegramBot:
      return context.tr('Telegram-бот');
  }
}

String _healthLabel(BuildContext context, AiHealthStatus status) {
  switch (status) {
    case AiHealthStatus.unknown:
      return context.tr('Не проверялся');
    case AiHealthStatus.ok:
      return context.tr('Работает');
    case AiHealthStatus.degraded:
      return context.tr('Деградация');
    case AiHealthStatus.down:
      return context.tr('Недоступен');
    case AiHealthStatus.blocked:
      return context.tr('Заблокирован');
  }
}

String _privacyLevelLabel(BuildContext context, AiPrivacyLevel level) {
  switch (level) {
    case AiPrivacyLevel.strictLocal:
      return context.tr('Строго локально');
    case AiPrivacyLevel.sanitizedCloud:
      return context.tr('Облако после очистки');
    case AiPrivacyLevel.fullCloud:
      return context.tr('Полное облако');
  }
}

String _privacyMaskingText(BuildContext context, AiPrivacyLevel level) {
  switch (level) {
    case AiPrivacyLevel.strictLocal:
      return context.tr(
        'Данные не покидают устройство: облако и Telegram-боты '
        'заблокированы на уровне кода.',
      );
    case AiPrivacyLevel.sanitizedCloud:
      return context.tr(
        'EXIF/GPS/XMP/IPTC удаляются, изображения сжимаются до 1024 px, '
        'паспорт, карты, телефоны, e-mail, СНИЛС/ИНН и ФИО заменяются на '
        '[MASKED].',
      );
    case AiPrivacyLevel.fullCloud:
      return context.tr(
        'Без маскирования: оригинальный запрос уходит в облако только при '
        'явном согласии и явном действии пользователя.',
      );
  }
}

String _privacyUsageText(BuildContext context, AiPrivacyLevel level) {
  switch (level) {
    case AiPrivacyLevel.strictLocal:
      return context.tr(
        'Документы, Личное, Семья, пароли, сканы и приватные фото.',
      );
    case AiPrivacyLevel.sanitizedCloud:
      return context.tr('Обычные фотографии и общие вопросы.');
    case AiPrivacyLevel.fullCloud:
      return context.tr('Только по явному подтверждению пользователя.');
  }
}

String _runModeLabel(BuildContext context, LocalModelRunMode mode) {
  switch (mode) {
    case LocalModelRunMode.gpu:
      return context.tr('GPU (VRAM)');
    case LocalModelRunMode.partialOffload:
      return context.tr('Частично на CPU');
    case LocalModelRunMode.cpu:
      return context.tr('CPU');
    case LocalModelRunMode.impossible:
      return context.tr('Не помещается');
  }
}

String _fitHint(BuildContext context, LocalModelFit fit) {
  switch (fit.reason) {
    case 'insufficient_disk':
      return context.tr('Недостаточно места на NVMe для файла модели.');
    case 'oom_ram':
      return context.tr('Недостаточно RAM: выберите меньшее квантование.');
    case 'insufficient_vram':
      return context.tr('Недостаточно VRAM: выберите меньшее квантование.');
    case 'vram_overflow_cpu_offload':
      return context.tr('Недостаточно VRAM: часть слоёв выгружается на CPU.');
    case 'fits_vram':
      return context.tr('Модель полностью помещается в VRAM GPU.');
    default:
      return context.tr('Модель запускается на CPU (медленнее, но без OOM).');
  }
}

// ---------------------------------------------------------------------------
// Диалог URL загрузки модели
// ---------------------------------------------------------------------------

class _ModelUrlEditResult {
  const _ModelUrlEditResult(this.url);

  final String url;
}

class _ModelUrlDialog extends StatefulWidget {
  const _ModelUrlDialog({required this.modelName, required this.initialUrl});

  final String modelName;
  final String initialUrl;

  @override
  State<_ModelUrlDialog> createState() => _ModelUrlDialogState();
}

class _ModelUrlDialogState extends State<_ModelUrlDialog> {
  late final TextEditingController _controller;
  String? _error;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialUrl);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    final raw = _controller.text.trim();
    if (raw.isEmpty) {
      Navigator.of(context).pop(const _ModelUrlEditResult(''));
      return;
    }
    final uri = Uri.tryParse(raw);
    final valid =
        !raw.contains(RegExp(r'\s')) &&
        uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;
    if (!valid) {
      setState(() {
        _error = 'Укажите корректный URL http(s):// с доменом и путём к файлу модели';
      });
      return;
    }
    Navigator.of(context).pop(_ModelUrlEditResult(raw));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return V2FormDialog(
      title: 'URL загрузки модели',
      icon: Icons.link_rounded,
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: const Text('Отмена'),
        ),
        FilledButton.icon(
          key: const Key('v2-model-url-save'),
          onPressed: _save,
          icon: const Icon(Icons.save_outlined, size: 18),
          label: const Text('Сохранить'),
        ),
      ],
      children: <Widget>[
        Text(
          widget.modelName,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        TextField(
          key: const Key('v2-model-url-input'),
          controller: _controller,
          autofocus: true,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          onSubmitted: (_) => _save(),
          decoration: InputDecoration(
            labelText: context.tr('Прямая ссылка на GGUF-файл'),
            hintText: 'https://example.com/model.gguf',
            prefixIcon: const Icon(Icons.link_rounded),
            errorText: _error,
            errorMaxLines: 3,
          ),
        ),
        const SizedBox(height: 10),
        const V2InfoBanner(
          message:
              'Ссылка хранится в локальном KV без секретов. Оставьте поле '
              'пустым и сохраните, чтобы сбросить пользовательский URL.',
          icon: Icons.info_outline_rounded,
        ),
      ],
    );
  }
}
