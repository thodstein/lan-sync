/// Раздел «AI-помощник галереи» LAN Sync v2.0: чат «Спроси свою галерею»
/// со стримингом, «Умная очистка» и карточка DocRadar / SnapVault.
library;

import 'dart:async';

import 'package:drift/drift.dart' show BaseAggregate, Expression, OrderingTerm;

import '../../core/database/app_database.dart';
import '../../v2/ai/ai_gallery_service.dart' as gal;
import '../../v2/ai/ai_router_engine.dart'
    show AiCancellationToken, AiRequestCancelledException;
import '../../v2/ai/privacy_gate.dart';
import '../../v2/pro/smart_cleanup_service.dart' as sc;
import '../../v2/v2_services.dart';
import '../l10n_ui.dart';
import 'v2_common.dart';

class GalleryAssistantSection extends StatefulWidget {
  const GalleryAssistantSection({
    super.key,
    required this.services,
    this.initialPrompt,
  });

  final V2Services services;

  /// Промпт из библиотеки шаблонов (донорский раздел), подставляется в поле
  /// вопроса при открытии.
  final String? initialPrompt;

  @override
  State<GalleryAssistantSection> createState() =>
      _GalleryAssistantSectionState();
}

class _GalleryAssistantSectionState extends State<GalleryAssistantSection> {
  int _tab = 0;

  // Чат.
  final TextEditingController _questionController = TextEditingController();
  final ScrollController _chatScrollController = ScrollController();
  List<AiChatSession> _sessions = const <AiChatSession>[];
  String? _sessionId;
  List<AiChatMessage> _messages = const <AiChatMessage>[];
  List<gal.GalleryAssetCard> _cards = const <gal.GalleryAssetCard>[];
  String _streamText = '';
  String _providerLabel = '';
  bool _sending = false;
  bool _chatLoading = true;
  String? _chatError;
  String? _lastQuestion;
  String _privacyWire = '';
  AiCancellationToken? _token;

  // Умная очистка.
  sc.SmartCleanupPlan? _cleanupPlan;
  sc.SmartCleanupReport? _cleanupReport;
  bool _cleanupScanning = false;
  bool _cleanupExecuting = false;
  String? _cleanupError;

  // DocRadar / SnapVault.
  Map<String, int> _annotationCounts = const <String, int>{};
  int _annotationTotal = 0;
  bool _annotationsLoading = true;
  String? _annotationsError;
  bool _snapConsent = false;
  bool _snapPlanning = false;
  bool _snapExecuting = false;
  gal.SnapVaultCleanupPlan? _snapPlan;
  gal.CleanupExecutionResult? _snapResult;
  String? _snapError;

  V2Services get _services => widget.services;

  bool _initialPromptApplied = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSessions());
    unawaited(_loadAnnotationCounts());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_initialPromptApplied) {
      _initialPromptApplied = true;
      final prompt = widget.initialPrompt?.trim() ?? '';
      if (prompt.isNotEmpty) {
        _questionController.text = context.tr(prompt);
      }
    }
  }

  @override
  void didUpdateWidget(covariant GalleryAssistantSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    final prompt = widget.initialPrompt?.trim() ?? '';
    if (prompt.isNotEmpty && widget.initialPrompt != oldWidget.initialPrompt) {
      _questionController.text = context.tr(prompt);
    }
  }

  @override
  void dispose() {
    _token?.cancel();
    _questionController.dispose();
    _chatScrollController.dispose();
    super.dispose();
  }

  // -------------------------------------------------------------------------
  // Чат
  // -------------------------------------------------------------------------

  Future<void> _loadSessions({String? selectId}) async {
    try {
      final rows =
          await (_services.db.select(_services.db.aiChatSessions)..orderBy([
                (table) => OrderingTerm.desc(table.updatedAtMs),
                (table) => OrderingTerm.desc(table.createdAtMs),
              ]))
              .get();
      if (!mounted) {
        return;
      }
      var selected = selectId ?? _sessionId;
      if (selected != null && !rows.any((row) => row.id == selected)) {
        selected = null;
      }
      setState(() {
        _sessions = rows;
        _sessionId = selected;
        _chatLoading = false;
      });
      if (selected != null) {
        await _loadMessages(selected);
      } else {
        if (!mounted) {
          return;
        }
        setState(() => _messages = const <AiChatMessage>[]);
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _chatLoading = false;
          _chatError = v2ErrorText(error);
        });
      }
    }
  }

  Future<void> _loadMessages(String sessionId) async {
    try {
      final rows =
          await (_services.db.select(_services.db.aiChatMessages)
                ..where((table) => table.sessionId.equals(sessionId))
                ..orderBy([
                  (table) => OrderingTerm.asc(table.createdAtMs),
                  (table) => OrderingTerm.asc(table.id),
                ]))
              .get();
      if (!mounted || _sessionId != sessionId) {
        return;
      }
      setState(() => _messages = rows);
    } catch (error) {
      if (mounted) {
        setState(() => _chatError = v2ErrorText(error));
      }
    }
  }

  Future<void> _selectSession(String? sessionId) async {
    if (_sending) {
      _token?.cancel();
    }
    setState(() {
      _sessionId = sessionId == null || sessionId.isEmpty ? null : sessionId;
      _messages = const <AiChatMessage>[];
      _cards = const <gal.GalleryAssetCard>[];
      _streamText = '';
      _providerLabel = '';
      _chatError = null;
    });
    if (_sessionId != null) {
      await _loadMessages(_sessionId!);
    }
  }

  void _newChat() {
    _token?.cancel();
    setState(() {
      _sessionId = null;
      _messages = const <AiChatMessage>[];
      _cards = const <gal.GalleryAssetCard>[];
      _streamText = '';
      _providerLabel = '';
      _chatError = null;
      _lastQuestion = null;
    });
  }

  Future<void> _sendQuestion([String? override]) async {
    if (_sending) {
      return;
    }
    final question = (override ?? _questionController.text).trim();
    if (question.isEmpty) {
      v2Snack(context, 'Введите вопрос о галерее');
      return;
    }
    final token = AiCancellationToken();
    final privacy = _privacyWire.isEmpty
        ? null
        : AiPrivacyLevelX.tryParse(_privacyWire);
    setState(() {
      _sending = true;
      _chatError = null;
      _streamText = '';
      _cards = const <gal.GalleryAssetCard>[];
      _providerLabel = '';
      _lastQuestion = question;
      _token = token;
    });
    if (override == null) {
      _questionController.clear();
    }
    try {
      final stream = _services.askGallery.askStream(
        question,
        sessionId: _sessionId,
        privacyLevel: privacy,
        token: token,
        explicitUserAction: true,
      );
      String? finishedSessionId;
      await for (final event in stream) {
        if (!mounted) {
          return;
        }
        if (event.cardsReady) {
          setState(() => _cards = event.cards);
        }
        if (event.delta.isNotEmpty) {
          setState(() => _streamText += event.delta);
        }
        if (event.done) {
          final result = event.result;
          if (result != null) {
            finishedSessionId = result.sessionId;
            if (result.providerLabel.trim().isNotEmpty) {
              setState(() => _providerLabel = result.providerLabel);
            } else if (result.providerId != null) {
              setState(() => _providerLabel = result.providerId!);
            }
          }
        }
      }
      if (!mounted) {
        return;
      }
      final targetSession = finishedSessionId ?? _sessionId;
      setState(() {
        _sending = false;
        _token = null;
        if (targetSession != null && targetSession.isNotEmpty) {
          _sessionId = targetSession;
        }
      });
      if (targetSession != null && targetSession.isNotEmpty) {
        await _loadSessions(selectId: targetSession);
      } else {
        await _loadSessions();
      }
      if (mounted) {
        setState(() {
          _streamText = '';
          _chatError = null;
        });
      }
      _scrollToBottom();
    } on AiRequestCancelledException {
      if (!mounted) {
        return;
      }
      setState(() {
        _sending = false;
        _token = null;
        _streamText = '';
      });
      await _loadSessions(selectId: _sessionId);
      if (mounted) {
        v2Snack(context, 'Генерация ответа остановлена');
      }
    } on gal.AskGalleryException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _sending = false;
        _token = null;
        _streamText = '';
        _chatError = error.message;
      });
      await _loadSessions(selectId: _sessionId);
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _sending = false;
        _token = null;
        _streamText = '';
        _chatError = v2ErrorText(error);
      });
      await _loadSessions(selectId: _sessionId);
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_chatScrollController.hasClients) {
        return;
      }
      _chatScrollController.jumpTo(
        _chatScrollController.position.maxScrollExtent,
      );
    });
  }

  // -------------------------------------------------------------------------
  // Умная очистка
  // -------------------------------------------------------------------------

  Future<void> _scanCleanup() async {
    if (_cleanupScanning || _cleanupExecuting) {
      return;
    }
    setState(() {
      _cleanupScanning = true;
      _cleanupError = null;
    });
    try {
      final plan = await _services.smartCleanup.scan();
      if (!mounted) {
        return;
      }
      setState(() {
        _cleanupPlan = plan;
        _cleanupReport = null;
        _cleanupScanning = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _cleanupScanning = false;
        _cleanupError = v2ErrorText(error);
      });
    }
  }

  Future<void> _executeCleanup() async {
    final plan = _cleanupPlan;
    if (plan == null || _cleanupExecuting) {
      return;
    }
    if (plan.candidates.isEmpty) {
      v2Snack(context, 'Нет кандидатов для очистки');
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Выполнить умную очистку?',
      message:
          'Будет перемещено в корзину LAN Sync ${plan.candidates.length} '
          'объект(ов) общим объёмом ${v2FormatBytes(plan.estimatedFreedBytes)}. '
          'Защищённые и недавние файлы не затрагиваются.',
      confirmLabel: 'Переместить в корзину',
      destructive: true,
      icon: Icons.cleaning_services_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _cleanupExecuting = true;
      _cleanupError = null;
    });
    try {
      final report = await _services.smartCleanup.execute(
        plan,
        userConfirmed: true,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _cleanupExecuting = false;
        _cleanupReport = report;
        _cleanupPlan = null;
      });
      if (report.skippedExpired) {
        v2Snack(context, 'План устарел — выполните сканирование заново');
      } else {
        v2Snack(
          context,
          '${context.tr('Очистка выполнена')}: '
          '${context.tr('удалено')} ${report.deletedCount}, '
          '${v2FormatBytes(report.freedBytes)}',
        );
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _cleanupExecuting = false;
        _cleanupError = v2ErrorText(error);
      });
    }
  }

  // -------------------------------------------------------------------------
  // DocRadar / SnapVault
  // -------------------------------------------------------------------------

  Future<void> _loadAnnotationCounts() async {
    if (mounted) {
      setState(() {
        _annotationsLoading = true;
        _annotationsError = null;
      });
    }
    try {
      final db = _services.db;
      final catExpr = db.aiAssetAnnotations.detectedCategory;
      final countExpr = db.aiAssetAnnotations.id.count();
      final query = db.selectOnly(db.aiAssetAnnotations)
        ..addColumns(<Expression<Object>>[catExpr, countExpr])
        ..groupBy(<Expression<Object>>[catExpr]);
      final rows = await query.get();
      final counts = <String, int>{};
      var total = 0;
      for (final row in rows) {
        final category = (row.read(catExpr) ?? 'other').trim();
        final count = row.read(countExpr) ?? 0;
        if (count <= 0) {
          continue;
        }
        counts[category.isEmpty ? 'other' : category] = count;
        total += count;
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _annotationCounts = counts;
        _annotationTotal = total;
        _annotationsLoading = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _annotationsLoading = false;
        _annotationsError = v2ErrorText(error);
      });
    }
  }

  Future<void> _planSnapTemporary() async {
    if (_snapPlanning || _snapExecuting) {
      return;
    }
    setState(() {
      _snapPlanning = true;
      _snapError = null;
    });
    try {
      final plan = await _services.snapVault.planTemporaryScreenshots(
        consentGranted: _snapConsent,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _snapPlan = plan;
        _snapResult = null;
        _snapPlanning = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _snapPlanning = false;
        _snapError = v2ErrorText(error);
      });
    }
  }

  Future<void> _executeSnapCleanup() async {
    if (!_snapConsent) {
      v2Snack(context, 'Сначала подтвердите согласие на автоудаление');
      return;
    }
    if (_snapExecuting) {
      return;
    }
    final confirmed = await v2Confirm(
      context,
      title: 'Удалить временные скриншоты?',
      message:
          'Временные скриншоты старше 30 дней будут перемещены в корзину '
          'LAN Sync. Защищённые (pinned) файлы не затрагиваются.',
      confirmLabel: 'Переместить в корзину',
      destructive: true,
      icon: Icons.delete_sweep_outlined,
    );
    if (!confirmed || !mounted) {
      return;
    }
    setState(() {
      _snapExecuting = true;
      _snapError = null;
    });
    try {
      final freshPlan = await _services.snapVault.planTemporaryScreenshots(
        consentGranted: true,
      );
      final result = await _services.snapVault.executePlan(
        freshPlan,
        consentGranted: true,
        markTrashed: false,
        deleteFile: (asset) async {
          try {
            await _services.offlineMedia.softDelete(asset.id);
            return true;
          } catch (_) {
            return false;
          }
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _snapExecuting = false;
        _snapResult = result;
        _snapPlan = freshPlan.items.isEmpty ? freshPlan : null;
      });
      if (result.executed) {
        v2Snack(
          context,
          '${context.tr('Удалено')}: ${result.deletedIds.length}, '
          '${v2FormatBytes(result.reclaimedBytes)}',
        );
      } else {
        v2Snack(
          context,
          result.reason == 'empty_plan'
              ? context.tr('Подходящих скриншотов нет')
              : context.tr('Удаление не выполнено'),
        );
      }
      unawaited(_loadAnnotationCounts());
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _snapExecuting = false;
        _snapError = v2ErrorText(error);
      });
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
                key: const Key('v2-gallery-tab-chat'),
                avatar: const Icon(Icons.chat_bubble_outline_rounded, size: 17),
                label: const Text('Спроси галерею'),
                selected: _tab == 0,
                onSelected: (_) => setState(() => _tab = 0),
              ),
              ChoiceChip(
                key: const Key('v2-gallery-tab-cleanup'),
                avatar: const Icon(Icons.cleaning_services_outlined, size: 17),
                label: const Text('Умная очистка'),
                selected: _tab == 1,
                onSelected: (_) => setState(() => _tab = 1),
              ),
              ChoiceChip(
                key: const Key('v2-gallery-tab-docradar'),
                avatar: const Icon(Icons.document_scanner_outlined, size: 17),
                label: const Text('DocRadar / SnapVault'),
                selected: _tab == 2,
                onSelected: (_) => setState(() => _tab = 2),
              ),
            ],
          ),
        ),
        Expanded(
          child: switch (_tab) {
            0 => _buildChatTab(context),
            1 => _buildCleanupTab(context),
            _ => _buildDocRadarTab(context),
          },
        ),
      ],
    );
  }

  // --- Чат ----------------------------------------------------------------

  Widget _buildChatTab(BuildContext context) {
    final sessionValue = _sessionId ?? '';
    return LayoutBuilder(
      builder: (context, constraints) {
        final headerMax = (constraints.maxHeight * 0.30).clamp(72.0, 280.0);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: headerMax),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Expanded(
                            child: V2Dropdown<String>(
                              key: const Key('v2-chat-session'),
                              value: sessionValue,
                              label: context.tr('Диалог'),
                              items: <(String, String)>[
                                ('', context.tr('Новый диалог')),
                                for (final session in _sessions)
                                  (session.id, _sessionTitle(session)),
                              ],
                              onChanged: _sending
                                  ? null
                                  : (value) => unawaited(_selectSession(value)),
                            ),
                          ),
                          IconButton(
                            key: const Key('v2-chat-new'),
                            tooltip: context.tr('Новый диалог'),
                            onPressed: _sending ? null : _newChat,
                            icon: const Icon(Icons.add_comment_outlined),
                          ),
                          IconButton(
                            tooltip: context.tr('Обновить'),
                            onPressed: _sending
                                ? null
                                : () => unawaited(_loadSessions()),
                            icon: const Icon(Icons.refresh_rounded),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      V2Dropdown<String>(
                        key: const Key('v2-chat-privacy'),
                        value: _privacyWire,
                        label: context.tr('Приватность вопроса'),
                        items: <(String, String)>[
                          ('', context.tr('Как у провайдера')),
                          (
                            AiPrivacyLevel.strictLocal.wireName,
                            '${AiPrivacyLevel.strictLocal.wireName} · '
                                '${context.tr('Строго локально')}',
                          ),
                          (
                            AiPrivacyLevel.sanitizedCloud.wireName,
                            '${AiPrivacyLevel.sanitizedCloud.wireName} · '
                                '${context.tr('Облако после очистки')}',
                          ),
                          (
                            AiPrivacyLevel.fullCloud.wireName,
                            '${AiPrivacyLevel.fullCloud.wireName} · '
                                '${context.tr('Полное облако')}',
                          ),
                        ],
                        onChanged: _sending
                            ? null
                            : (value) => setState(() => _privacyWire = value),
                      ),
                      const SizedBox(height: 6),
                      SingleChildScrollView(
                        key: const Key('v2-chat-templates'),
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: <Widget>[
                            for (final template
                                in _services.donors.promptTemplates())
                              Padding(
                                padding: const EdgeInsets.only(right: 6),
                                child: ActionChip(
                                  key: Key('v2-chat-template-${template.id}'),
                                  avatar: Icon(
                                    _templateIcon(template.category),
                                    size: 16,
                                  ),
                                  label: Text(context.tr(template.titleKey)),
                                  tooltip: context.tr(template.titleKey),
                                  onPressed: _sending
                                      ? null
                                      : () {
                                          setState(() {
                                            _questionController.text = context
                                                .tr(template.prompt);
                                            _chatError = null;
                                          });
                                        },
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(child: _buildChatMessages(context)),
            if (_chatError != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
                child: V2ErrorBanner(
                  message: _chatError!,
                  onRetry: _lastQuestion == null
                      ? null
                      : () => unawaited(_sendQuestion(_lastQuestion)),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  Expanded(
                    child: TextField(
                      key: const Key('v2-chat-input'),
                      controller: _questionController,
                      minLines: 1,
                      maxLines: 3,
                      enabled: !_sending,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => unawaited(_sendQuestion()),
                      decoration: InputDecoration(
                        hintText: context.tr(
                          'Спросите о фото, людях, документах…',
                        ),
                        prefixIcon: const Icon(Icons.auto_awesome_rounded),
                        isDense: true,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  if (_sending)
                    IconButton.filledTonal(
                      key: const Key('v2-chat-cancel'),
                      tooltip: context.tr('Остановить генерацию'),
                      onPressed: () => _token?.cancel(),
                      icon: const Icon(Icons.stop_rounded),
                    )
                  else
                    IconButton.filled(
                      key: const Key('v2-chat-send'),
                      tooltip: context.tr('Отправить вопрос'),
                      onPressed: () => unawaited(_sendQuestion()),
                      icon: const Icon(Icons.send_rounded),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildChatMessages(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_chatLoading) {
      return const SingleChildScrollView(
        child: V2LoadingState(label: 'Загрузка истории…'),
      );
    }
    final hasStream = _sending && _streamText.isNotEmpty;
    final showEmpty = _messages.isEmpty && !_sending && _cards.isEmpty;
    if (showEmpty) {
      return SingleChildScrollView(
        child: V2EmptyState(
          icon: Icons.chat_bubble_outline_rounded,
          title: 'Спросите свою галерею',
          subtitle:
              'Например: «Найди фото с котом» или «Покажи квитанции за '
              'этот месяц». Поиск идёт по локальному индексу, ответ — через '
              'AI-роутер с Privacy Gate.',
        ),
      );
    }
    final extra = (hasStream || _sending ? 1 : 0) + (_cards.isNotEmpty ? 1 : 0);
    return ListView.builder(
      key: const Key('v2-chat-messages'),
      controller: _chatScrollController,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
      itemCount: _messages.length + extra,
      itemBuilder: (context, index) {
        if (index < _messages.length) {
          final message = _messages[index];
          return _buildMessageBubble(context, message);
        }
        final cursor = index - _messages.length;
        if (cursor == 0 && (hasStream || _sending)) {
          return Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      _sending ? context.tr('AI думает…') : context.tr('Ответ'),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (_streamText.isNotEmpty)
                  _buildBubbleShell(
                    context,
                    role: 'assistant',
                    child: Text(_streamText),
                  ),
              ],
            ),
          );
        }
        return _buildCardsList(context);
      },
    );
  }

  Widget _buildMessageBubble(BuildContext context, AiChatMessage message) {
    final theme = Theme.of(context);
    final isUser = message.role == 'user';
    final meta = StringBuffer(
      v2FormatDateTime(
        DateTime.fromMillisecondsSinceEpoch(message.createdAtMs),
      ),
    );
    if (message.latencyMs != null) {
      meta.write(' · ${message.latencyMs} ${context.tr('мс')}');
    }
    if (message.tokens != null && message.tokens! > 0) {
      meta.write(' · ${message.tokens} ${context.tr('токенов')}');
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: isUser
            ? CrossAxisAlignment.end
            : CrossAxisAlignment.start,
        children: <Widget>[
          _buildBubbleShell(
            context,
            role: message.role,
            child: SelectableText(message.content),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 2, left: 4, right: 4),
            child: Text(
              meta.toString(),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBubbleShell(
    BuildContext context, {
    required String role,
    required Widget child,
  }) {
    final scheme = Theme.of(context).colorScheme;
    final isUser = role == 'user';
    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: MediaQuery.sizeOf(context).width * 0.78,
        ),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: isUser
                ? scheme.primaryContainer
                : scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(14),
          ),
          child: child,
        ),
      ),
    );
  }

  Widget _buildCardsList(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: <Widget>[
              Text(
                context.tr('Найденные ассеты'),
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (_providerLabel.isNotEmpty)
                V2Pill(label: _providerLabel, icon: Icons.smart_toy_outlined),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              for (final card in _cards)
                SizedBox(
                  width: 220,
                  child: V2SectionCard(
                    padding: const EdgeInsets.all(10),
                    children: <Widget>[
                      Row(
                        children: <Widget>[
                          Icon(
                            _mimeIcon(card.mimeType),
                            size: 18,
                            color: theme.colorScheme.primary,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              card.caption.trim().isEmpty
                                  ? context.tr('Без подписи')
                                  : card.caption,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall?.copyWith(
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        v2FormatDateTime(
                          DateTime.fromMillisecondsSinceEpoch(
                            card.createdAtMs,
                            isUtc: true,
                          ),
                        ),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        card.mimeType +
                            (card.category == null ||
                                    card.category!.trim().isEmpty
                                ? ''
                                : ' · ${card.category}'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      if (card.extractedText.trim().isNotEmpty) ...<Widget>[
                        const SizedBox(height: 4),
                        Text(
                          card.extractedText,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }

  String _sessionTitle(AiChatSession session) {
    final title = session.title.trim();
    if (title.isEmpty) {
      return v2FormatDateTime(
        DateTime.fromMillisecondsSinceEpoch(session.updatedAtMs),
      );
    }
    return title.length > 60 ? '${title.substring(0, 60)}…' : title;
  }

  // --- Умная очистка ------------------------------------------------------

  Widget _buildCleanupTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          const V2InfoBanner(
            message:
                'Умная очистка находит дубли, серии, размытые/тёмные кадры и '
                'периодические скриншоты. Удаление — только после '
                'подтверждения; файлы перемещаются в корзину LAN Sync.',
            icon: Icons.cleaning_services_outlined,
          ),
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: <Widget>[
              FilledButton.icon(
                key: const Key('v2-cleanup-scan'),
                onPressed: _cleanupScanning || _cleanupExecuting
                    ? null
                    : () => unawaited(_scanCleanup()),
                icon: _cleanupScanning
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.search_rounded, size: 18),
                label: const Text('Сканировать галерею'),
              ),
              if (_cleanupPlan != null)
                FilledButton.tonalIcon(
                  key: const Key('v2-cleanup-execute'),
                  onPressed: _cleanupExecuting
                      ? null
                      : () => unawaited(_executeCleanup()),
                  icon: _cleanupExecuting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.delete_sweep_outlined, size: 18),
                  label: const Text('Переместить в корзину'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (_cleanupError != null) ...<Widget>[
            V2ErrorBanner(
              message: _cleanupError!,
              onRetry: () => unawaited(_scanCleanup()),
            ),
            const SizedBox(height: 10),
          ],
          if (_cleanupScanning && _cleanupPlan == null)
            const V2LoadingState(label: 'Анализ галереи…'),
          if (_cleanupReport != null) ...<Widget>[
            V2SectionCard(
              icon: Icons.task_alt_rounded,
              title: 'Отчёт об очистке',
              children: <Widget>[
                V2MetaRow(
                  label: context.tr('Удалено'),
                  value: '${_cleanupReport!.deletedCount}',
                ),
                V2MetaRow(
                  label: context.tr('Освобождено'),
                  value: v2FormatBytes(_cleanupReport!.freedBytes),
                ),
                V2MetaRow(
                  label: context.tr('Ошибок'),
                  value: '${_cleanupReport!.failedItemIds.length}',
                ),
                if (_cleanupReport!.skippedExpired)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: V2InfoBanner(
                      message:
                          'План устарел (срок действия 30 минут). Запустите '
                          'сканирование заново.',
                      icon: Icons.schedule_rounded,
                    ),
                  ),
                if (_cleanupReport!.truncatedByRunLimit)
                  const Padding(
                    padding: EdgeInsets.only(top: 6),
                    child: V2InfoBanner(
                      message:
                          'Обработана только часть кандидатов (лимит за один '
                          'запуск). Повторите сканирование.',
                      icon: Icons.info_outline_rounded,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 4),
          ],
          if (_cleanupPlan != null)
            _buildCleanupPlanCard(context)
          else if (!_cleanupScanning && _cleanupReport == null)
            V2EmptyState(
              icon: Icons.auto_fix_high_rounded,
              title: 'План очистки ещё не построен',
              subtitle:
                  'Нажмите «Сканировать галерею», чтобы оценить дубли, серии, '
                  'размытые и тёмные кадры, а также скриншоты с таймерами.',
              actionLabel: 'Сканировать галерею',
              onAction: () => unawaited(_scanCleanup()),
            ),
          const SizedBox(height: 4),
          Text(
            'Недавние файлы (моложе 1 дня) и защищённые (избранные/pinned) '
            'автоматически исключаются.',
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCleanupPlanCard(BuildContext context) {
    final plan = _cleanupPlan!;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final counts = plan.candidateCounts;
    return V2SectionCard(
      icon: Icons.fact_check_outlined,
      title: 'План умной очистки',
      subtitle:
          'Просканировано: ${plan.scannedItems} · защищено: '
          '${plan.protectedSkipped} · недавних: ${plan.recentSkipped}',
      children: <Widget>[
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            V2Pill(
              label: '${context.tr('Кандидатов')}: ${plan.candidates.length}',
              icon: Icons.inventory_2_outlined,
            ),
            V2Pill(
              label: v2FormatBytes(plan.estimatedFreedBytes),
              icon: Icons.sd_storage_outlined,
              color: scheme.primary,
            ),
            if (plan.truncatedByLimit)
              V2Pill(
                label: context.tr('Список усечён лимитом'),
                icon: Icons.warning_amber_rounded,
                color: scheme.tertiary,
              ),
          ],
        ),
        const SizedBox(height: 8),
        for (final category in sc.CleanupCategory.values)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    _cleanupCategoryLabel(context, category),
                    style: theme.textTheme.bodySmall,
                  ),
                ),
                Text(
                  '${counts[category] ?? 0}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          ),
        if (plan.candidates.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: V2InfoBanner(
              message: 'Подходящих файлов не найдено — галерея в порядке.',
              icon: Icons.check_circle_outline_rounded,
            ),
          )
        else ...<Widget>[
          const Divider(height: 20),
          Text(
            context.tr('Кандидаты (первые 12)'),
            style: theme.textTheme.labelMedium?.copyWith(
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 4),
          for (final candidate in plan.candidates.take(12))
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(
                children: <Widget>[
                  Icon(
                    _cleanupCategoryIcon(candidate.category),
                    size: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      candidate.item.path,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    v2FormatBytes(candidate.estimatedBytes),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          if (plan.candidates.length > 12)
            Text(
              '… ${context.tr('и ещё')} ${plan.candidates.length - 12}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
        ],
      ],
    );
  }

  // --- DocRadar / SnapVault -----------------------------------------------

  Widget _buildDocRadarTab(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final plan = _snapPlan;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          V2SectionCard(
            icon: Icons.document_scanner_outlined,
            title: 'DocRadar / SnapVault',
            subtitle: 'Распознанные документы и временные скриншоты',
            trailing: IconButton(
              tooltip: context.tr('Обновить'),
              onPressed: () => unawaited(_loadAnnotationCounts()),
              icon: const Icon(Icons.refresh_rounded, size: 20),
            ),
            children: <Widget>[
              if (_annotationsLoading)
                const V2LoadingState(label: 'Загрузка аннотаций…')
              else if (_annotationsError != null)
                V2ErrorState(
                  message: _annotationsError!,
                  onRetry: () => unawaited(_loadAnnotationCounts()),
                )
              else if (_annotationTotal == 0)
                const V2EmptyState(
                  icon: Icons.document_scanner_outlined,
                  title: 'Аннотаций пока нет',
                  subtitle:
                      'DocRadar классифицирует квитанции, чеки, пароли, '
                      'документы, рецепты и мемы после анализа ассетов.',
                )
              else ...<Widget>[
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: <Widget>[
                    for (final wire in _docCategories)
                      V2Pill(
                        label:
                            '${_docCategoryLabel(context, wire)}: '
                            '${_annotationCounts[wire] ?? 0}',
                        icon: _docCategoryIcon(wire),
                        color: (_annotationCounts[wire] ?? 0) > 0
                            ? scheme.primary
                            : scheme.onSurfaceVariant,
                      ),
                  ],
                ),
                if (_annotationCounts.keys.any(
                  (key) => !_docCategories.contains(key),
                )) ...<Widget>[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: <Widget>[
                      for (final entry in _annotationCounts.entries)
                        if (!_docCategories.contains(entry.key))
                          V2Pill(
                            label:
                                '${_docCategoryLabel(context, entry.key)}: '
                                '${entry.value}',
                            icon: Icons.label_outline_rounded,
                          ),
                    ],
                  ),
                ],
                const SizedBox(height: 8),
                Text(
                  '${context.tr('Всего аннотаций')}: $_annotationTotal',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
              const SizedBox(height: 10),
              const V2InfoBanner(
                message:
                    'Автоудаление временных скриншотов старше 30 дней '
                    'выполняется только после явного согласия. Защищённые и '
                    'недавние файлы не затрагиваются.',
                icon: Icons.timer_outlined,
              ),
            ],
          ),
          V2SectionCard(
            icon: Icons.auto_delete_outlined,
            title: 'Временные скриншоты (30 дней)',
            children: <Widget>[
              SwitchListTile(
                key: const Key('v2-snap-consent'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Согласие на автоудаление скриншотов'),
                subtitle: Text(
                  _snapConsent
                      ? context.tr('Согласие дано')
                      : context.tr('Согласие не дано'),
                ),
                value: _snapConsent,
                onChanged: _snapExecuting
                    ? null
                    : (value) => setState(() => _snapConsent = value),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: <Widget>[
                  OutlinedButton.icon(
                    key: const Key('v2-snap-plan'),
                    onPressed: _snapPlanning || _snapExecuting
                        ? null
                        : () => unawaited(_planSnapTemporary()),
                    icon: _snapPlanning
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.fact_check_outlined, size: 18),
                    label: const Text('Показать план'),
                  ),
                  FilledButton.tonalIcon(
                    key: const Key('v2-snap-execute'),
                    onPressed:
                        !_snapConsent ||
                            _snapExecuting ||
                            (plan != null && plan.items.isEmpty)
                        ? null
                        : () => unawaited(_executeSnapCleanup()),
                    icon: _snapExecuting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.delete_sweep_outlined, size: 18),
                    label: const Text('Переместить в корзину'),
                  ),
                ],
              ),
              if (!_snapConsent)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: V2InfoBanner(
                    message:
                        'Без согласия удаление недоступно: можно только '
                        'посмотреть план.',
                    icon: Icons.lock_outline_rounded,
                  ),
                ),
              if (_snapError != null) ...<Widget>[
                const SizedBox(height: 8),
                V2ErrorBanner(message: _snapError!),
              ],
              if (plan != null) ...<Widget>[
                const SizedBox(height: 10),
                if (plan.items.isEmpty)
                  const V2InfoBanner(
                    message: 'Временных скриншотов старше 30 дней нет.',
                    icon: Icons.check_circle_outline_rounded,
                  )
                else ...<Widget>[
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: <Widget>[
                      V2Pill(
                        label:
                            '${context.tr('Кандидатов')}: ${plan.items.length}',
                        icon: Icons.photo_library_outlined,
                      ),
                      V2Pill(
                        label: v2FormatBytes(plan.totalBytes),
                        icon: Icons.sd_storage_outlined,
                      ),
                      V2Pill(
                        label:
                            '${context.tr('Старше')} ${plan.maxAge.inDays} ${context.tr('дней')}',
                        icon: Icons.timer_outlined,
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  for (final item in plan.items.take(10))
                    Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            Icons.screenshot_outlined,
                            size: 15,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              item.relativePath,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.bodySmall,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${item.ageDays.toStringAsFixed(0)} ${context.tr('дн.')} · '
                            '${v2FormatBytes(item.sizeBytes)}',
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (plan.items.length > 10)
                    Text(
                      '… ${context.tr('и ещё')} ${plan.items.length - 10}',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ],
              if (_snapResult != null) ...<Widget>[
                const SizedBox(height: 10),
                V2InfoBanner(
                  icon: _snapResult!.executed
                      ? Icons.task_alt_rounded
                      : Icons.info_outline_rounded,
                  message: _snapResult!.executed
                      ? '${context.tr('Удалено')}: '
                            '${_snapResult!.deletedIds.length}, '
                            '${v2FormatBytes(_snapResult!.reclaimedBytes)}'
                            '${_snapResult!.failedIds.isEmpty ? '' : ' · ${context.tr('Ошибок')}: ${_snapResult!.failedIds.length}'}'
                      : context.tr('Удаление не выполнено'),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Вспомогательные функции
// ---------------------------------------------------------------------------

const List<String> _docCategories = <String>[
  'receipt',
  'check',
  'password',
  'document',
  'recipe',
  'meme',
];

String _cleanupCategoryLabel(
  BuildContext context,
  sc.CleanupCategory category,
) {
  switch (category) {
    case sc.CleanupCategory.duplicate:
      return context.tr('Дубликаты');
    case sc.CleanupCategory.series:
      return context.tr('Серии');
    case sc.CleanupCategory.blurry:
      return context.tr('Размытые');
    case sc.CleanupCategory.dark:
      return context.tr('Тёмные');
    case sc.CleanupCategory.timerScreenshot:
      return context.tr('Скриншоты с таймерами');
  }
}

IconData _templateIcon(String category) {
  switch (category) {
    case 'photo':
      return Icons.photo_outlined;
    case 'documents':
      return Icons.receipt_long_outlined;
    case 'meeting':
      return Icons.groups_outlined;
    case 'duplicates':
      return Icons.copy_all_rounded;
    case 'screenshot':
      return Icons.screenshot_outlined;
    case 'video':
      return Icons.videocam_outlined;
    default:
      return Icons.auto_awesome_rounded;
  }
}

IconData _cleanupCategoryIcon(sc.CleanupCategory category) {
  switch (category) {
    case sc.CleanupCategory.duplicate:
      return Icons.copy_all_rounded;
    case sc.CleanupCategory.series:
      return Icons.burst_mode_outlined;
    case sc.CleanupCategory.blurry:
      return Icons.blur_on_rounded;
    case sc.CleanupCategory.dark:
      return Icons.dark_mode_outlined;
    case sc.CleanupCategory.timerScreenshot:
      return Icons.timer_outlined;
  }
}

String _docCategoryLabel(BuildContext context, String wire) {
  switch (wire) {
    case 'receipt':
      return context.tr('Квитанция');
    case 'check':
      return context.tr('Чек');
    case 'password':
      return context.tr('Пароль');
    case 'document':
      return context.tr('Документ');
    case 'recipe':
      return context.tr('Рецепт');
    case 'meme':
      return context.tr('Мем');
    case 'screenshot':
      return context.tr('Скриншот');
    default:
      return context.tr('Другое');
  }
}

IconData _docCategoryIcon(String wire) {
  switch (wire) {
    case 'receipt':
      return Icons.receipt_long_outlined;
    case 'check':
      return Icons.receipt_outlined;
    case 'password':
      return Icons.password_rounded;
    case 'document':
      return Icons.description_outlined;
    case 'recipe':
      return Icons.restaurant_menu_rounded;
    case 'meme':
      return Icons.emoji_emotions_outlined;
    case 'screenshot':
      return Icons.screenshot_outlined;
    default:
      return Icons.label_outline_rounded;
  }
}

IconData _mimeIcon(String mime) {
  final lower = mime.toLowerCase();
  if (lower.startsWith('video/')) {
    return Icons.videocam_outlined;
  }
  if (lower.startsWith('audio/')) {
    return Icons.audiotrack_rounded;
  }
  if (lower.startsWith('image/')) {
    return Icons.image_outlined;
  }
  return Icons.insert_drive_file_outlined;
}
