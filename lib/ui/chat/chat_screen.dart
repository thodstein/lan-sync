/// Экран LAN-чата 2.0: личные и групповые чаты, ответы, реакции, голосовые
/// сообщения, статусы присутствия, поиск, вложения и история уведомлений
/// с ответом на телефон.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../core/database/app_database.dart';
import '../../network/transport/peer_lookup.dart';
import '../../sync/chat/chat_export_service.dart';
import '../../sync/chat/lan_chat_service.dart';
import '../../sync/chat/video_call_service.dart';
import '../../sync/chat/voice_call_service.dart';
import '../l10n_ui.dart';
import 'call_screen.dart';
import 'chat_threads_dialog.dart';
import 'video_call_screen.dart';
import '../providers.dart';
import '../ui_formatters.dart';

/// Фильтры поиска по истории чата.
enum _ChatSearchFilter { all, text, attachments, voice, pinned }

/// Фильтр поиска по периоду сообщений.
enum _ChatPeriodFilter { all, today, week, month }

/// Краткое превью сообщения (общее для списка, плашек и диалогов).
String _chatMessagePreview(ChatMessageRow message) {
  if (message.body.trim().isNotEmpty) {
    return message.body.trim();
  }
  if (message.kind == 'voice') {
    return 'Голосовое сообщение';
  }
  if (message.attachmentName.isNotEmpty) {
    return 'Вложение: ${message.attachmentName}';
  }
  return 'Сообщение';
}

/// Видна ли экранная клавиатура.
///
/// [Scaffold] с `resizeToAvoidBottomInset` вырезает `viewInsets.bottom` из
/// [MediaQuery] для тела экрана, поэтому читаем исходные inset'ы окна через
/// [MediaQueryData.fromView], а не `MediaQuery.viewInsetsOf(context)`.
bool isKeyboardVisibleInView(BuildContext context) {
  final view = View.of(context);
  return MediaQueryData.fromView(view).viewInsets.bottom > 80;
}

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen>
    with WidgetsBindingObserver {
  final TextEditingController _controller = TextEditingController();
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();
  final AudioRecorder _recorder = AudioRecorder();
  bool _sending = false;
  bool _keyboardVisible = false;
  String _searchQuery = '';
  String _selectedGroupId = '';
  List<ChatGroup> _groups = const <ChatGroup>[];
  List<ChatThreadPinRow> _pinnedThreads = const <ChatThreadPinRow>[];
  ChatPresence _localPresence = ChatPresence(
    status: 'available',
    updatedAt: DateTime.now(),
  );
  ChatPresence? _remotePresence;
  ChatMessageRow? _replyTo;
  bool _recording = false;
  DateTime? _recordStartedAt;
  int _recordElapsedMs = 0;
  Timer? _recordTimer;
  Timer? _typingTimer;
  ChatTypingEvent? _remoteTyping;
  StreamSubscription<ChatPresence>? _presenceSubscription;
  StreamSubscription<ChatMessageRow>? _messageSubscription;
  StreamSubscription<ChatTypingEvent>? _typingSubscription;

  // Chat 2.1: пагинация, поиск по всей истории, закрепления, галерея.
  static const int _pageSize = 50;
  final Map<String, GlobalKey> _messageKeys = <String, GlobalKey>{};
  List<ChatMessageRow> _messages = const <ChatMessageRow>[];
  bool _loadingInitial = true;
  bool _loadingOlder = false;
  bool _syncing = false;
  bool _syncQueued = false;
  String? _loadError;
  int _totalCount = 0;
  bool _hasMoreOlder = false;
  ChatMessageCursor? _oldestCursor;
  List<ChatMessageRow> _pinnedMessages = const <ChatMessageRow>[];
  Timer? _searchDebounce;
  _ChatSearchFilter _searchFilter = _ChatSearchFilter.all;
  _ChatPeriodFilter _periodFilter = _ChatPeriodFilter.all;
  String _senderFilter = '';
  List<String> _senders = const <String>[];
  List<ChatMessageRow>? _searchResults;
  String _searchResultsKey = '';
  bool _searchLoading = false;
  bool _searchLoadingMore = false;
  bool _searchHasMore = false;
  ChatMessageCursor? _searchCursor;
  int _searchTotal = 0;
  String? _searchError;
  int _searchToken = 0;
  String? _highlightedMessageId;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final services = ref.read(appServicesProvider);
      unawaited(services.db.setKv(KvKeys.chatUnread, '0'));
      unawaited(services.chat.flushPendingMessages());
      unawaited(services.chat.markIncomingRead());
      unawaited(_loadMeta());
      unawaited(_reloadConversation());
      _presenceSubscription = services.chat.presenceEvents.listen((presence) {
        if (!mounted) {
          return;
        }
        setState(() {
          final active = services.engine.activeConnection;
          final activeId = active?.remoteDeviceId;
          if (activeId != null && activeId.isNotEmpty) {
            _remotePresence = presence;
          }
        });
      });
      _messageSubscription = services.chat.events.listen((message) {
        if (!mounted) {
          return;
        }
        if (message.groupId.isNotEmpty &&
            !_groups.any((group) => group.id == message.groupId)) {
          unawaited(_loadMeta());
        }
        _onChatDataChanged();
      });
      _typingSubscription = services.chat.typingEvents.listen((event) {
        if (!mounted) {
          return;
        }
        _typingTimer?.cancel();
        _typingTimer = null;
        if (!event.typing) {
          if (_remoteTyping != null) {
            setState(() => _remoteTyping = null);
          }
          return;
        }
        setState(() => _remoteTyping = event);
        final remaining = event.expiresAt.difference(DateTime.now().toUtc());
        _typingTimer = Timer(
          remaining.isNegative
              ? Duration.zero
              : remaining + const Duration(milliseconds: 150),
          () {
            if (!mounted) {
              return;
            }
            setState(() => _remoteTyping = null);
          },
        );
      });
    });
  }

  Future<void> _startVoiceCall() async {
    final services = ref.read(appServicesProvider);
    final connection = services.engine.activeConnection;
    final peerId = connection?.remoteDeviceId ?? '';
    if (peerId.isEmpty) {
      _snack('Нет активного соединения с устройством для звонка');
      return;
    }
    if (services.voiceCall.hasActiveCall) {
      _snack('Уже идёт звонок');
      return;
    }
    try {
      await services.voiceCall.startCall(
        peerId: peerId,
        peerName: connection?.peer?.name ?? 'Собеседник',
      );
    } on CallException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось позвонить: $error');
    }
  }

  void _showCallHistory() {
    showDialog<void>(
      context: context,
      builder: (_) =>
          CallHistoryDialog(service: ref.read(appServicesProvider).voiceCall),
    );
  }

  Future<void> _startVideoCall() async {
    final services = ref.read(appServicesProvider);
    final video = services.videoCall;
    if (video == null) {
      _snack('Видеозвонки недоступны');
      return;
    }
    final connection = services.engine.activeConnection;
    final peerId = connection?.remoteDeviceId ?? '';
    if (peerId.isEmpty) {
      _snack('Нет активного соединения с устройством для звонка');
      return;
    }
    if (services.voiceCall.hasActiveCall || video.hasActiveCall) {
      _snack('Уже идёт звонок');
      return;
    }
    try {
      await video.startCall(
        peerId: peerId,
        peerName: connection?.peer?.name ?? 'Собеседник',
      );
    } on VideoCallException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось начать видеозвонок: $error');
    }
  }

  void _showVideoCallHistory() {
    final video = ref.read(appServicesProvider).videoCall;
    if (video == null) {
      _snack('Видеозвонки недоступны');
      return;
    }
    showDialog<void>(
      context: context,
      builder: (_) => VideoCallHistoryDialog(service: video),
    );
  }

  void _openThread(ChatMessageRow message) {
    final chat = ref.read(appServicesProvider).chat;
    final rootId = message.threadRootId.isEmpty
        ? message.id
        : message.threadRootId;
    showDialog<void>(
      context: context,
      builder: (_) => ChatThreadDialog(
        chat: chat,
        rootId: rootId,
        rootPreview: _previewOf(message),
      ),
    );
  }

  void _openMessageHistory(ChatMessageRow message) {
    showDialog<void>(
      context: context,
      builder: (_) => ChatMessageHistoryDialog(
        chat: ref.read(appServicesProvider).chat,
        messageId: message.id,
        messagePreview: _previewOf(message),
      ),
    );
  }

  Future<void> _openGroupKeys() async {
    final services = ref.read(appServicesProvider);
    final groups = _groups;
    ChatGroup? selected;
    for (final group in groups) {
      if (group.id == _selectedGroupId) {
        selected = group;
        break;
      }
    }
    if (selected == null) {
      return;
    }
    final keys = services.chat.groupKeys;
    if (keys == null) {
      _snack('Сервис групповых ключей недоступен');
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (_) => ChatGroupKeysDialog(
        service: keys,
        groupId: selected!.id,
        memberIds: selected.memberIds,
        groupName: selected.name,
        memberNames: selected.memberNames,
        onKeyChanged: () async {
          await services.chat.distributeGroupKeyEnvelopes(selected!.id);
        },
      ),
    );
  }

  Future<void> _loadMeta() async {
    final services = ref.read(appServicesProvider);
    final groups = await services.chat.loadGroups();
    final local = await services.chat.getLocalPresence();
    final pinnedThreads = await services.chat.loadPinnedThreads();
    if (!mounted) {
      return;
    }
    var selectionReset = false;
    setState(() {
      _groups = groups;
      _localPresence = local;
      _pinnedThreads = pinnedThreads;
      if (_selectedGroupId.isNotEmpty &&
          !groups.any((group) => group.id == _selectedGroupId)) {
        _selectedGroupId = '';
        selectionReset = true;
      }
    });
    if (selectionReset) {
      await _reloadConversation(showLoading: false);
    }
  }

  String? get _activeGroupId =>
      _selectedGroupId.isEmpty ? null : _selectedGroupId;

  bool get _isPersonalConversation => _selectedGroupId.isEmpty;

  String get _currentThreadKey =>
      ChatThreadKey.forConversation(groupId: _selectedGroupId);

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) {
      return;
    }
    if (position.pixels >= position.maxScrollExtent - 220 &&
        _hasMoreOlder &&
        !_loadingOlder &&
        !_loadingInitial &&
        !_hasActiveSearch) {
      unawaited(_loadOlder());
    }
  }

  void _onChatDataChanged() {
    if (!mounted || _loadingInitial) {
      return;
    }
    unawaited(_syncConversation());
    if (_hasActiveSearch) {
      unawaited(_runSearch());
    }
  }

  void _selectConversation(String value) {
    if (_selectedGroupId == value) {
      return;
    }
    _searchDebounce?.cancel();
    _searchToken++;
    setState(() {
      _selectedGroupId = value;
      _replyTo = null;
      _messages = const <ChatMessageRow>[];
      _pinnedMessages = const <ChatMessageRow>[];
      _totalCount = 0;
      _hasMoreOlder = false;
      _oldestCursor = null;
      _loadingInitial = true;
      _loadingOlder = false;
      _loadError = null;
      _senderFilter = '';
      _senders = const <String>[];
      _messageKeys.clear();
      _highlightedMessageId = null;
      _resetSearchState();
    });
    unawaited(_reloadConversation(showLoading: false));
    if (_hasActiveSearch) {
      unawaited(_runSearch());
    }
  }

  static int _compareMessagesAsc(ChatMessageRow a, ChatMessageRow b) {
    final byTime = a.sentAt.compareTo(b.sentAt);
    return byTime != 0 ? byTime : a.id.compareTo(b.id);
  }

  Future<void> _reloadConversation({bool showLoading = true}) async {
    final conversationId = _selectedGroupId;
    final services = ref.read(appServicesProvider);
    if (showLoading && mounted) {
      setState(() {
        _loadingInitial = true;
        _loadError = null;
      });
    }
    try {
      final page = await services.chat.loadMessagesPage(
        groupId: _activeGroupId,
        personalOnly: _isPersonalConversation,
        limit: _pageSize,
      );
      final pinned = await services.chat.getPinnedMessages(
        groupId: _activeGroupId,
        personalOnly: _isPersonalConversation,
      );
      final senders = await services.chat.loadSenders(
        groupId: _activeGroupId,
        personalOnly: _isPersonalConversation,
      );
      if (!mounted || conversationId != _selectedGroupId) {
        return;
      }
      setState(() {
        _messages = page.messages;
        _totalCount = page.totalCount;
        _hasMoreOlder = page.hasMore;
        _oldestCursor = page.nextCursor;
        _pinnedMessages = pinned;
        _senders = senders;
        if (_senderFilter.isNotEmpty && !senders.contains(_senderFilter)) {
          _senderFilter = '';
        }
        _loadingInitial = false;
        _loadError = null;
      });
      if (_hasActiveSearch) {
        unawaited(_runSearch());
      }
    } catch (error) {
      if (!mounted || conversationId != _selectedGroupId) {
        return;
      }
      if (_messages.isEmpty) {
        setState(() {
          _loadingInitial = false;
          _loadError = '$error';
        });
      } else {
        setState(() => _loadingInitial = false);
      }
    }
  }

  /// Актуализирует уже загруженное окно сообщений после изменений в БД
  /// (новые входящие, статусы, правки, удаления, закрепления).
  Future<void> _syncConversation() async {
    if (_syncing) {
      _syncQueued = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _syncQueued = false;
        final conversationId = _selectedGroupId;
        final services = ref.read(appServicesProvider);
        final loadedCount = _messages.length;
        final refreshLimit = loadedCount.clamp(_pageSize, 500);
        final page = await services.chat.loadMessagesPage(
          groupId: _activeGroupId,
          personalOnly: _isPersonalConversation,
          limit: refreshLimit,
        );
        final pinned = await services.chat.getPinnedMessages(
          groupId: _activeGroupId,
          personalOnly: _isPersonalConversation,
        );
        if (!mounted || conversationId != _selectedGroupId) {
          return;
        }
        final merged = <String, ChatMessageRow>{};
        if (loadedCount > refreshLimit && page.messages.isNotEmpty) {
          final oldestInPage = page.messages.first;
          for (final message in _messages) {
            if (_compareMessagesAsc(message, oldestInPage) < 0) {
              merged[message.id] = message;
            }
          }
        }
        for (final message in page.messages) {
          merged[message.id] = message;
        }
        final sorted = merged.values.toList()..sort(_compareMessagesAsc);
        setState(() {
          _messages = sorted;
          _totalCount = page.totalCount;
          _hasMoreOlder = sorted.length < page.totalCount;
          _oldestCursor = sorted.isEmpty
              ? null
              : ChatMessageCursor(
                  sentAt: sorted.first.sentAt,
                  id: sorted.first.id,
                );
          _pinnedMessages = pinned;
          _loadingInitial = false;
          _loadError = null;
        });
      } while (_syncQueued && mounted);
    } catch (_) {
      // Фоновая синхронизация не должна ломать экран; ошибка покажется при
      // явной перезагрузке/повторе.
    } finally {
      _syncing = false;
    }
  }

  Future<void> _loadOlder() async {
    if (_loadingOlder || !_hasMoreOlder || _loadingInitial) {
      return;
    }
    final cursor =
        _oldestCursor ??
        (_messages.isEmpty
            ? null
            : ChatMessageCursor(
                sentAt: _messages.first.sentAt,
                id: _messages.first.id,
              ));
    if (cursor == null) {
      return;
    }
    final conversationId = _selectedGroupId;
    setState(() => _loadingOlder = true);
    try {
      final services = ref.read(appServicesProvider);
      final page = await services.chat.loadMessagesPage(
        groupId: _activeGroupId,
        personalOnly: _isPersonalConversation,
        limit: _pageSize,
        before: cursor,
      );
      if (!mounted || conversationId != _selectedGroupId) {
        return;
      }
      final existing = <String, ChatMessageRow>{
        for (final message in _messages) message.id: message,
      };
      final older = page.messages
          .where((message) => !existing.containsKey(message.id))
          .toList(growable: false);
      final merged = <ChatMessageRow>[...older, ..._messages]
        ..sort(_compareMessagesAsc);
      setState(() {
        _messages = merged;
        _totalCount = page.totalCount;
        _hasMoreOlder = page.hasMore;
        _oldestCursor = merged.isEmpty
            ? null
            : ChatMessageCursor(
                sentAt: merged.first.sentAt,
                id: merged.first.id,
              );
        _loadingOlder = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() => _loadingOlder = false);
      _snack('Не удалось загрузить сообщения: $error');
    }
  }

  Future<void> _loadOlderOrShowError() async {
    if (_hasMoreOlder && !_loadingOlder) {
      await _loadOlder();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _keyboardVisible = isKeyboardVisibleInView(context);
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted) {
      return;
    }
    final visible = isKeyboardVisibleInView(context);
    if (visible != _keyboardVisible) {
      setState(() => _keyboardVisible = visible);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _recordTimer?.cancel();
    _typingTimer?.cancel();
    _searchDebounce?.cancel();
    _highlightTimer?.cancel();
    _scrollController.removeListener(_onScroll);
    unawaited(_recorder.dispose());
    unawaited(_presenceSubscription?.cancel());
    unawaited(_messageSubscription?.cancel());
    unawaited(_typingSubscription?.cancel());
    _controller.dispose();
    _searchController.dispose();
    _scrollController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  String _previewOf(ChatMessageRow message) => _chatMessagePreview(message);

  void _startReply(ChatMessageRow message) {
    setState(() => _replyTo = message);
    _focusNode.requestFocus();
  }

  Future<void> _react(ChatMessageRow message) async {
    const emojis = <String>['👍', '❤️', '😂', '😮', '😢', '🔥'];
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Реакция на сообщение'),
        content: Wrap(
          spacing: 6,
          runSpacing: 6,
          children: <Widget>[
            for (final emoji in emojis)
              InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () => Navigator.of(dialogContext).pop(emoji),
                child: Container(
                  width: 56,
                  height: 52,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: message.reaction == emoji
                        ? Theme.of(dialogContext).colorScheme.primaryContainer
                        : Theme.of(dialogContext)
                              .colorScheme
                              .surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text(emoji, style: const TextStyle(fontSize: 24)),
                ),
              ),
          ],
        ),
        actions: <Widget>[
          if (message.reaction.isNotEmpty)
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(''),
              child: const Text('Убрать реакцию'),
            ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Отмена'),
          ),
        ],
      ),
    );
    if (selected == null || !mounted) {
      return;
    }
    try {
      await ref
          .read(appServicesProvider)
          .chat
          .setReaction(message.id, selected);
    } catch (error) {
      _snack('Не удалось поставить реакцию: $error');
    }
  }

  Future<void> _editMessage(ChatMessageRow message) async {
    final text = await showDialog<String>(
      context: context,
      builder: (dialogContext) => _EditMessageDialog(initialText: message.body),
    );
    if (text == null || !mounted) {
      return;
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _snack('Текст сообщения не может быть пустым');
      return;
    }
    if (trimmed == message.body) {
      return;
    }
    try {
      await ref.read(appServicesProvider).chat.editMessage(message.id, trimmed);
      _snack('Сообщение изменено.');
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось изменить сообщение: $error');
    }
  }

  Future<void> _confirmDelete(ChatMessageRow message) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить сообщение?'),
        content: const Text(
          'Сообщение будет удалено в истории LAN-чата на этом устройстве и, если партнёр на связи, на сопряжённом устройстве.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      await ref
          .read(appServicesProvider)
          .chat
          .deleteMessageWithHistory(message.id);
    } catch (error) {
      _snack('Не удалось удалить сообщение: $error');
    }
  }

  Future<void> _forwardMessage(ChatMessageRow message) async {
    final services = ref.read(appServicesProvider);
    var groups = _groups;
    if (groups.isEmpty) {
      groups = await services.chat.loadGroups();
    }
    if (!mounted) {
      return;
    }
    final selected = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final maxWidth = (MediaQuery.sizeOf(dialogContext).width - 112)
            .clamp(260.0, 420.0)
            .toDouble();
        return AlertDialog(
          icon: const Icon(Icons.forward_rounded),
          title: const Text('Переслать сообщение'),
          content: SizedBox(
            width: maxWidth,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.person_outline_rounded),
                    title: const Text('Личный чат'),
                    subtitle: const Text('Выбранному сопряжённому устройству'),
                    onTap: () => Navigator.of(dialogContext).pop(''),
                  ),
                  for (final group in groups)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: const Icon(Icons.group_outlined),
                      title: Text(
                        group.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      subtitle: Text('Участников: ${group.memberIds.length}'),
                      onTap: () => Navigator.of(dialogContext).pop(group.id),
                    ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Отмена'),
            ),
          ],
        );
      },
    );
    if (selected == null || !mounted) {
      return;
    }
    final groupId = selected.isEmpty ? null : selected;
    try {
      await services.chat.forwardMessage(message, targetGroupId: groupId);
      if (!mounted) {
        return;
      }
      if (groupId == null) {
        _snack('Сообщение переслано');
      } else {
        final group = groups.where((item) => item.id == groupId).firstOrNull;
        final groupName = group?.name.trim() ?? '';
        _snack(
          groupName.isEmpty
              ? 'Сообщение переслано'
              : 'Сообщение переслано в группу «$groupName»',
        );
      }
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось переслать сообщение: $error');
    }
  }

  Future<void> _saveAttachment(ChatMessageRow message) async {
    final path = message.attachmentPath.trim();
    if (path.isEmpty) {
      _snack('Вложение ещё не получено');
      return;
    }
    try {
      final source = File(path);
      if (!await source.exists()) {
        _snack('Вложение ещё не получено');
        return;
      }
      Directory? baseDir;
      try {
        baseDir = await getDownloadsDirectory();
      } catch (_) {
        baseDir = null;
      }
      if (baseDir == null) {
        try {
          baseDir = await getApplicationDocumentsDirectory();
        } catch (_) {
          baseDir = null;
        }
      }
      if (baseDir == null) {
        _snack('Не удалось определить папку для сохранения вложения');
        return;
      }
      final folder = Directory(p.join(baseDir.path, 'LAN Sync Chat'));
      await folder.create(recursive: true);
      final rawName = message.attachmentName.trim().isNotEmpty
          ? message.attachmentName.trim()
          : path;
      var fileName = p.basename(rawName.replaceAll('\\', '/'));
      if (fileName.isEmpty || fileName == '.' || fileName == '..') {
        fileName = 'attachment';
      }
      final baseName = p.basenameWithoutExtension(fileName);
      final extension = p.extension(fileName);
      var targetPath = p.join(folder.path, fileName);
      var counter = 2;
      while (await File(targetPath).exists()) {
        targetPath = p.join(folder.path, '$baseName ($counter)$extension');
        counter++;
      }
      await source.copy(targetPath);
      _snack('Файл сохранён: $targetPath');
    } catch (error) {
      _snack('Не удалось сохранить вложение: $error');
    }
  }

  Future<void> _openAttachment(ChatMessageRow message) async {
    final path = message.attachmentPath.trim();
    if (path.isEmpty) {
      _snack('Вложение ещё не получено');
      return;
    }
    try {
      final exists = await File(path).exists();
      if (!exists) {
        _snack('Вложение ещё не получено');
        return;
      }
      if (Platform.isWindows) {
        await Process.start('explorer', <String>['/select,', path]);
        return;
      }
      if (Platform.isLinux) {
        try {
          await Process.start('xdg-open', <String>[path]);
          return;
        } catch (_) {
          // Дальше — сохранение копии в загрузки.
        }
      }
      if (Platform.isMacOS) {
        try {
          await Process.start('open', <String>[path]);
          return;
        } catch (_) {
          // Дальше — сохранение копии в загрузки.
        }
      }
      // На Android (и при недоступности системного открытия) сохраняем копию
      // вложения в загрузки, чтобы файл можно было открыть вручную.
      await _saveAttachment(message);
    } catch (error) {
      _snack('Не удалось открыть вложение: $error');
    }
  }

  Future<void> _setStatus() async {
    final services = ref.read(appServicesProvider);
    final controller = TextEditingController(text: _localPresence.text);
    var status = _localPresence.status;
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              icon: const Icon(Icons.mood_rounded),
              title: const Text('Мой статус в LAN-чате'),
              content: SizedBox(
                width: 420,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    SegmentedButton<String>(
                      segments: const <ButtonSegment<String>>[
                        ButtonSegment<String>(
                          value: 'available',
                          label: Text('На связи'),
                          icon: Icon(Icons.check_circle_outline_rounded),
                        ),
                        ButtonSegment<String>(
                          value: 'busy',
                          label: Text('Занят'),
                          icon: Icon(Icons.do_not_disturb_on_outlined),
                        ),
                        ButtonSegment<String>(
                          value: 'dnd',
                          label: Text('Не беспокоить'),
                          icon: Icon(Icons.block_rounded),
                        ),
                      ],
                      selected: <String>{status},
                      onSelectionChanged: (selection) =>
                          setDialogState(() => status = selection.first),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: controller,
                      decoration: InputDecoration(
                        labelText: context.tr('Текст статуса'),
                        prefixIcon: const Icon(Icons.edit_note_rounded),
                      ),
                    ),
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('Сохранить'),
                ),
              ],
            );
          },
        );
      },
    );
    if (saved != true) {
      return;
    }
    try {
      final presence = await services.chat.setLocalPresence(
        status,
        controller.text,
      );
      if (mounted) {
        setState(() => _localPresence = presence);
      }
      _snack('Статус обновлён: ${presence.label}');
    } catch (error) {
      _snack('Не удалось обновить статус: $error');
    }
  }

  Future<void> _createGroup() async {
    final services = ref.read(appServicesProvider);
    final peers = await listPairedPeers(services.db);
    if (!mounted) {
      return;
    }
    if (peers.isEmpty) {
      _snack('Сначала сопрягите хотя бы одно устройство.');
      return;
    }
    final nameController = TextEditingController();
    final selected = <String>{};
    final names = <String, String>{
      for (final peer in peers) peer.deviceId: peer.name,
    };
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            return AlertDialog(
              icon: const Icon(Icons.group_add_rounded),
              title: const Text('Новая группа'),
              content: SizedBox(
                width: 460,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    TextField(
                      controller: nameController,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: context.tr('Название группы'),
                        prefixIcon: const Icon(Icons.group_rounded),
                      ),
                    ),
                    const SizedBox(height: 10),
                    const Text('Участники (сопряжённые устройства):'),
                    const SizedBox(height: 4),
                    for (final peer in peers)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                        value: selected.contains(peer.deviceId),
                        title: Text(peer.name),
                        subtitle: Text(peer.platform),
                        onChanged: (value) {
                          setDialogState(() {
                            if (value == true) {
                              selected.add(peer.deviceId);
                            } else {
                              selected.remove(peer.deviceId);
                            }
                          });
                        },
                      ),
                  ],
                ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(false),
                  child: const Text('Отмена'),
                ),
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  child: const Text('Создать группу'),
                ),
              ],
            );
          },
        );
      },
    );
    if (created != true || !mounted) {
      return;
    }
    try {
      final group = await services.chat.createGroup(
        name: nameController.text,
        memberIds: selected.toList(growable: false),
        memberNames: names,
      );
      await _loadMeta();
      if (mounted) {
        setState(() => _selectedGroupId = group.id);
      }
      _snack('Группа «${group.name}» создана.');
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось создать группу: $error');
    }
  }

  Future<void> _manageSelectedGroup(ChatGroup group) async {
    final action = await showDialog<_GroupManageAction>(
      context: context,
      builder: (dialogContext) => _GroupManageDialog(group: group),
    );
    if (action == null || !mounted) {
      return;
    }
    switch (action) {
      case _GroupManageAction.saved:
        await _loadMeta();
        if (mounted) {
          _snack('Группа обновлена');
        }
      case _GroupManageAction.left:
        if (mounted) {
          setState(() => _selectedGroupId = '');
        }
        await _loadMeta();
        if (mounted) {
          _snack('Вы покинули группу');
        }
    }
  }

  Future<void> _showNotificationHistory() async {
    final services = ref.read(appServicesProvider);
    final notifications = await services.db.getNotificationEntries(limit: 200);
    final logs = await services.db.getLogs(limit: 500);
    final logNotifications = logs
        .where((entry) => entry.direction == 'notification')
        .toList(growable: false);
    if (!mounted) {
      return;
    }
    final searchController = TextEditingController();
    var query = '';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final normalized = query.trim().toLowerCase();
            final filtered = notifications
                .where(
                  (entry) =>
                      normalized.isEmpty ||
                      entry.title.toLowerCase().contains(normalized) ||
                      entry.body.toLowerCase().contains(normalized) ||
                      entry.appName.toLowerCase().contains(normalized) ||
                      entry.deviceName.toLowerCase().contains(normalized),
                )
                .toList(growable: false);
            final filteredLogs = logNotifications
                .where(
                  (entry) =>
                      normalized.isEmpty ||
                      entry.fileName.toLowerCase().contains(normalized) ||
                      entry.message.toLowerCase().contains(normalized),
                )
                .toList(growable: false);
            return AlertDialog(
              icon: const Icon(Icons.notifications_active_outlined),
              title: const Text('Центр уведомлений'),
              content: SizedBox(
                width: 680,
                height: 520,
                child: Column(
                  children: <Widget>[
                    TextField(
                      controller: searchController,
                      onChanged: (value) => setDialogState(() => query = value),
                      decoration: InputDecoration(
                        labelText: context.tr('Поиск по уведомлениям'),
                        prefixIcon: const Icon(Icons.search_rounded),
                        suffixIcon: query.isEmpty
                            ? null
                            : IconButton(
                                icon: const Icon(Icons.clear_rounded),
                                onPressed: () {
                                  searchController.clear();
                                  setDialogState(() => query = '');
                                },
                              ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Expanded(
                      child: notifications.isEmpty && logNotifications.isEmpty
                          ? Center(
                              child: Text(
                                'Зеркалированных уведомлений пока нет.',
                                style: Theme.of(context).textTheme.bodyMedium,
                              ),
                            )
                          : notifications.isNotEmpty
                          ? ListView.separated(
                              itemCount: filtered.length,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final entry = filtered[index];
                                final title = entry.title.isEmpty
                                    ? (entry.appName.isEmpty
                                          ? entry.packageName
                                          : entry.appName)
                                    : '${entry.appName}: ${entry.title}';
                                return ListTile(
                                  dense: true,
                                  leading: const Icon(
                                    Icons.notifications_outlined,
                                  ),
                                  title: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    '${entry.body.isEmpty ? 'Без текста' : entry.body}\n${entry.deviceName} · ${formatDateTime(entry.postedAt.toLocal())}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                  isThreeLine: true,
                                  trailing: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      if (entry.canReply)
                                        OutlinedButton.icon(
                                          onPressed: () async {
                                            final replyController =
                                                TextEditingController();
                                            final text = await showDialog<String>(
                                              context: context,
                                              builder: (replyContext) => AlertDialog(
                                                icon: const Icon(
                                                  Icons.reply_rounded,
                                                ),
                                                title: Text(
                                                  'Ответ на уведомление · ${entry.appName}',
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                content: TextField(
                                                  controller: replyController,
                                                  autofocus: true,
                                                  minLines: 1,
                                                  maxLines: 4,
                                                  decoration: InputDecoration(
                                                    labelText: context.tr(
                                                      'Ответ',
                                                    ),
                                                    prefixIcon: const Icon(
                                                      Icons.message_outlined,
                                                    ),
                                                  ),
                                                ),
                                                actions: <Widget>[
                                                  TextButton(
                                                    onPressed: () =>
                                                        Navigator.of(
                                                          replyContext,
                                                        ).pop(),
                                                    child: const Text('Отмена'),
                                                  ),
                                                  FilledButton(
                                                    onPressed: () =>
                                                        Navigator.of(
                                                          replyContext,
                                                        ).pop(
                                                          replyController.text,
                                                        ),
                                                    child: const Text(
                                                      'Отправить',
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            );
                                            if (text == null ||
                                                !context.mounted) {
                                              return;
                                            }
                                            final ok = await services
                                                .notificationMirror
                                                .replyToNotification(
                                                  entry,
                                                  text,
                                                );
                                            if (context.mounted) {
                                              ScaffoldMessenger.of(context)
                                                ..hideCurrentSnackBar()
                                                ..showSnackBar(
                                                  SnackBar(
                                                    content: Text(
                                                      ok
                                                          ? 'Ответ отправлен на устройство.'
                                                          : 'Не удалось отправить ответ — телефон не на связи.',
                                                    ),
                                                  ),
                                                );
                                            }
                                          },
                                          icon: const Icon(
                                            Icons.reply_rounded,
                                            size: 16,
                                          ),
                                          label: const Text('Ответить'),
                                        ),
                                      IconButton(
                                        tooltip: context.tr(
                                          'Удалить из истории',
                                        ),
                                        icon: const Icon(
                                          Icons.delete_outline_rounded,
                                          size: 18,
                                        ),
                                        onPressed: () async {
                                          await services.db
                                              .deleteNotificationEntry(
                                                entry.id,
                                              );
                                          if (context.mounted) {
                                            setDialogState(() {});
                                          }
                                        },
                                      ),
                                    ],
                                  ),
                                );
                              },
                            )
                          : ListView.separated(
                              itemCount: filteredLogs.length,
                              separatorBuilder: (_, _) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final entry = filteredLogs[index];
                                return ListTile(
                                  dense: true,
                                  leading: const Icon(
                                    Icons.notifications_outlined,
                                  ),
                                  title: Text(
                                    entry.fileName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: Text(
                                    '${entry.message}\n${formatDateTime(entry.timestamp)}',
                                    style: Theme.of(context)
                                        .textTheme
                                        .bodySmall,
                                  ),
                                  isThreeLine: true,
                                );
                              },
                            ),
                    ),
                  ],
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
      },
    );
  }

  // ---------------------------------------------------------------------------
  // Chat 2.1: поиск по истории, закрепления, галерея, шифрованный экспорт
  // ---------------------------------------------------------------------------

  bool get _hasActiveSearch =>
      _searchQuery.trim().isNotEmpty ||
      _searchFilter != _ChatSearchFilter.all ||
      _periodFilter != _ChatPeriodFilter.all ||
      _senderFilter.isNotEmpty;

  String get _searchKey =>
      '${_searchQuery.trim().toLowerCase()}|${_searchFilter.name}|'
      '${_periodFilter.name}|$_senderFilter';

  void _resetSearchState() {
    _searchResults = null;
    _searchResultsKey = '';
    _searchError = null;
    _searchLoading = false;
    _searchLoadingMore = false;
    _searchHasMore = false;
    _searchCursor = null;
    _searchTotal = 0;
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchToken++;
    setState(() {
      _searchQuery = value;
      _resetSearchState();
    });
    if (!_hasActiveSearch) {
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 280), () {
      if (mounted) {
        unawaited(_runSearch());
      }
    });
  }

  void _clearSearch() {
    _searchDebounce?.cancel();
    _searchToken++;
    _searchController.clear();
    setState(() {
      _searchQuery = '';
      _searchFilter = _ChatSearchFilter.all;
      _periodFilter = _ChatPeriodFilter.all;
      _senderFilter = '';
      _resetSearchState();
    });
  }

  void _setSearchFilter(_ChatSearchFilter filter) {
    if (_searchFilter == filter) {
      return;
    }
    _searchDebounce?.cancel();
    _searchToken++;
    setState(() {
      _searchFilter = filter;
      _resetSearchState();
    });
    if (_hasActiveSearch) {
      unawaited(_runSearch());
    }
  }

  void _setPeriodFilter(_ChatPeriodFilter period) {
    if (_periodFilter == period) {
      return;
    }
    _searchDebounce?.cancel();
    _searchToken++;
    setState(() {
      _periodFilter = period;
      _resetSearchState();
    });
    if (_hasActiveSearch) {
      unawaited(_runSearch());
    }
  }

  void _setSenderFilter(String sender) {
    if (_senderFilter == sender) {
      return;
    }
    _searchDebounce?.cancel();
    _searchToken++;
    setState(() {
      _senderFilter = sender;
      _resetSearchState();
    });
    if (_hasActiveSearch) {
      unawaited(_runSearch());
    }
  }

  DateTime? _periodStartUtc() {
    final now = DateTime.now();
    switch (_periodFilter) {
      case _ChatPeriodFilter.all:
        return null;
      case _ChatPeriodFilter.today:
        return DateTime(now.year, now.month, now.day).toUtc();
      case _ChatPeriodFilter.week:
        return now.toUtc().subtract(const Duration(days: 7));
      case _ChatPeriodFilter.month:
        return now.toUtc().subtract(const Duration(days: 30));
    }
  }

  List<ChatMessageRow> _localSearchFallback() {
    final query = _searchQuery.trim().toLowerCase();
    final fromLocal = _periodStartUtc()?.toLocal();
    final filtered = _messages
        .where((message) {
          if (query.isNotEmpty) {
            final haystack =
                '${message.body}\n${message.attachmentName}\n${message.senderName}'
                    .toLowerCase();
            if (!haystack.contains(query)) {
              return false;
            }
          }
          switch (_searchFilter) {
            case _ChatSearchFilter.all:
              break;
            case _ChatSearchFilter.text:
              if (message.kind != 'text' || message.attachmentName.isNotEmpty) {
                return false;
              }
            case _ChatSearchFilter.attachments:
              if (message.attachmentName.isEmpty || message.kind == 'voice') {
                return false;
              }
            case _ChatSearchFilter.voice:
              if (message.kind != 'voice') {
                return false;
              }
            case _ChatSearchFilter.pinned:
              if (!message.isPinned) {
                return false;
              }
          }
          if (_senderFilter.isNotEmpty && message.senderName != _senderFilter) {
            return false;
          }
          if (fromLocal != null &&
              message.sentAt.toLocal().isBefore(fromLocal)) {
            return false;
          }
          return true;
        })
        .toList(growable: false);
    filtered.sort((a, b) {
      final byTime = b.sentAt.compareTo(a.sentAt);
      return byTime != 0 ? byTime : b.id.compareTo(a.id);
    });
    return filtered;
  }

  Future<void> _runSearch({bool loadMore = false}) async {
    if (!_hasActiveSearch) {
      if (mounted) {
        setState(_resetSearchState);
      }
      return;
    }
    final query = _searchQuery.trim();
    final key = _searchKey;
    final groupId = _activeGroupId;
    final personalOnly = _isPersonalConversation;
    final before = loadMore ? _searchCursor : null;
    if (loadMore && (before == null || !_searchHasMore || _searchLoadingMore)) {
      return;
    }
    final token = loadMore ? _searchToken : ++_searchToken;
    final services = ref.read(appServicesProvider);
    setState(() {
      if (loadMore) {
        _searchLoadingMore = true;
      } else {
        _searchLoading = true;
        _searchError = null;
        _searchLoadingMore = false;
      }
    });
    try {
      final String? kind = switch (_searchFilter) {
        _ChatSearchFilter.text => 'text',
        _ChatSearchFilter.attachments => 'file',
        _ChatSearchFilter.voice => 'voice',
        _ChatSearchFilter.all || _ChatSearchFilter.pinned => null,
      };
      final result = await services.chat.searchMessages(
        query,
        groupId: groupId,
        personalOnly: personalOnly,
        kind: kind,
        senderName: _senderFilter.isEmpty ? null : _senderFilter,
        pinnedOnly: _searchFilter == _ChatSearchFilter.pinned,
        from: _periodStartUtc(),
        limit: _pageSize,
        before: before,
      );
      if (!mounted || token != _searchToken || key != _searchKey) {
        return;
      }
      setState(() {
        if (loadMore && _searchResults != null) {
          final existing = <String, ChatMessageRow>{
            for (final message in _searchResults!) message.id: message,
          };
          final merged = <ChatMessageRow>[
            ..._searchResults!,
            ...result.messages.where(
              (message) => !existing.containsKey(message.id),
            ),
          ];
          _searchResults = merged;
        } else {
          _searchResults = List<ChatMessageRow>.of(result.messages);
        }
        _searchResultsKey = key;
        _searchHasMore = result.hasMore;
        _searchCursor = result.nextCursor;
        _searchTotal = result.totalCount;
        _searchLoading = false;
        _searchLoadingMore = false;
        _searchError = null;
      });
    } catch (error) {
      if (!mounted || token != _searchToken) {
        return;
      }
      if (loadMore) {
        setState(() => _searchLoadingMore = false);
        _snack('Не удалось загрузить результаты поиска: $error');
      } else {
        setState(() {
          _searchLoading = false;
          _searchLoadingMore = false;
          _searchError = '$error';
        });
      }
    }
  }

  GlobalKey _messageKeyFor(String id) {
    return _messageKeys.putIfAbsent(
      id,
      () => GlobalKey(debugLabel: 'chat-message-$id'),
    );
  }

  Future<void> _togglePin(ChatMessageRow message) async {
    final services = ref.read(appServicesProvider);
    final pin = !message.isPinned;
    try {
      await services.chat.setMessagePinned(message.id, pin);
      if (!mounted) {
        return;
      }
      _snack(pin ? 'Сообщение закреплено' : 'Сообщение откреплено');
      await _syncConversation();
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось изменить закрепление сообщения: $error');
    }
  }

  Future<void> _toggleThreadPin() async {
    final services = ref.read(appServicesProvider);
    final key = _currentThreadKey;
    final pinned = _pinnedThreads.any((pin) => pin.threadKey == key);
    try {
      if (pinned) {
        await services.chat.unpinThread(key);
      } else {
        await services.chat.pinThread(key);
      }
      final pins = await services.chat.loadPinnedThreads();
      if (!mounted) {
        return;
      }
      setState(() => _pinnedThreads = pins);
      _snack(pinned ? 'Чат откреплён' : 'Чат закреплён');
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось обновить закрепление чата: $error');
    }
  }

  Future<void> _showPinnedMessages() async {
    final services = ref.read(appServicesProvider);
    var pins = _pinnedMessages.isNotEmpty
        ? List<ChatMessageRow>.of(_pinnedMessages)
        : await services.chat.getPinnedMessages(
            groupId: _activeGroupId,
            personalOnly: _isPersonalConversation,
          );
    if (!mounted) {
      return;
    }
    final selected = await showDialog<ChatMessageRow>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            final theme = Theme.of(context);
            final scheme = theme.colorScheme;
            final maxWidth = (MediaQuery.sizeOf(context).width - 96)
                .clamp(220.0, 520.0)
                .toDouble();
            final maxHeight = (MediaQuery.sizeOf(context).height * 0.6)
                .clamp(200.0, 520.0)
                .toDouble();
            return AlertDialog(
              icon: const Icon(Icons.push_pin_rounded),
              title: const Text('Закреплённые сообщения'),
              content: SizedBox(
                width: maxWidth,
                height: maxHeight,
                child: pins.isEmpty
                    ? Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            Icon(
                              Icons.push_pin_outlined,
                              size: 40,
                              color: scheme.onSurfaceVariant,
                            ),
                            const SizedBox(height: 8),
                            const Text(
                              'Закреплённых сообщений нет.',
                              textAlign: TextAlign.center,
                            ),
                          ],
                        ),
                      )
                    : ListView.separated(
                        itemCount: pins.length,
                        separatorBuilder: (_, _) => const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final message = pins[index];
                          final sender = message.outgoing
                              ? 'Вы'
                              : (message.senderName.trim().isEmpty
                                    ? 'Собеседник'
                                    : message.senderName.trim());
                          return ListTile(
                            dense: true,
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(
                              Icons.push_pin_rounded,
                              size: 20,
                            ),
                            title: Text(
                              _chatMessagePreview(message),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '$sender · ${formatDateTime(message.sentAt)}',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onTap: () =>
                                Navigator.of(dialogContext).pop(message),
                            trailing: IconButton(
                              tooltip: context.tr('Открепить'),
                              visualDensity: VisualDensity.compact,
                              padding: const EdgeInsets.all(6),
                              constraints: const BoxConstraints(
                                minWidth: 36,
                                minHeight: 40,
                              ),
                              icon: const Icon(
                                Icons.push_pin_outlined,
                                size: 18,
                              ),
                              onPressed: () async {
                                try {
                                  await services.chat.setMessagePinned(
                                    message.id,
                                    false,
                                  );
                                  pins = List<ChatMessageRow>.of(
                                    await services.chat.getPinnedMessages(
                                      groupId: _activeGroupId,
                                      personalOnly: _isPersonalConversation,
                                    ),
                                  );
                                  if (!mounted) {
                                    return;
                                  }
                                  setDialogState(() {});
                                  unawaited(_syncConversation());
                                  if (_hasActiveSearch) {
                                    unawaited(_runSearch());
                                  }
                                } on ChatException catch (error) {
                                  _snack(error.message);
                                }
                              },
                            ),
                          );
                        },
                      ),
              ),
              actions: <Widget>[
                TextButton(
                  onPressed: () => Navigator.of(dialogContext).pop(),
                  child: const Text('Закрыть'),
                ),
              ],
            );
          },
        );
      },
    );
    if (selected != null && mounted) {
      await _handleOpenMessage(selected);
    }
  }

  Future<void> _handleOpenMessage(ChatMessageRow message) async {
    final index = _messages.indexWhere((item) => item.id == message.id);
    if (index >= 0) {
      await _jumpToLoadedMessage(_messages[index]);
      return;
    }
    ChatMessageRow? fresh;
    try {
      fresh = await ref.read(appServicesProvider).db.getChatMessage(message.id);
    } catch (_) {
      fresh = null;
    }
    if (!mounted) {
      return;
    }
    if (fresh == null) {
      _snack('Сообщение не найдено');
      return;
    }
    await _showMessageDetails(fresh);
  }

  Future<void> _jumpToLoadedMessage(ChatMessageRow message) async {
    if (!mounted) {
      return;
    }
    _highlightTimer?.cancel();
    setState(() => _highlightedMessageId = message.id);
    _highlightTimer = Timer(const Duration(seconds: 4), () {
      if (mounted && _highlightedMessageId == message.id) {
        setState(() => _highlightedMessageId = null);
      }
    });
    var targetContext = _messageKeys[message.id]?.currentContext;
    if (targetContext == null && _scrollController.hasClients) {
      final index = _messages.indexWhere((item) => item.id == message.id);
      if (index >= 0) {
        final reversedIndex = _messages.length - 1 - index;
        final maxExtent = _scrollController.position.maxScrollExtent;
        final fraction = _messages.length <= 1
            ? 0.0
            : reversedIndex / (_messages.length - 1);
        await _scrollController.animateTo(
          (maxExtent * fraction).clamp(0.0, maxExtent),
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
        );
        await WidgetsBinding.instance.endOfFrame;
        targetContext = _messageKeys[message.id]?.currentContext;
      }
    }
    if (!mounted) {
      return;
    }
    final target = targetContext ?? _messageKeys[message.id]?.currentContext;
    if (target == null || !target.mounted) {
      return;
    }
    await Scrollable.ensureVisible(
      target,
      alignment: 0.5,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOut,
    );
  }

  Future<void> _showMessageDetails(ChatMessageRow message) async {
    final action = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final scheme = theme.colorScheme;
        final maxWidth = (MediaQuery.sizeOf(dialogContext).width - 96)
            .clamp(220.0, 520.0)
            .toDouble();
        final sender = message.outgoing
            ? 'Вы'
            : (message.senderName.trim().isEmpty
                  ? 'Собеседник'
                  : message.senderName.trim());
        return AlertDialog(
          icon: const Icon(Icons.forum_outlined),
          title: const Text('Сообщение'),
          content: SizedBox(
            width: maxWidth,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '$sender · ${formatDateTime(message.sentAt)}',
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  if (message.replyPreview.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      'Ответ: ${message.replyPreview}',
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                  if (message.attachmentName.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: scheme.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        children: <Widget>[
                          Icon(
                            message.kind == 'voice'
                                ? Icons.mic_rounded
                                : Icons.attach_file_rounded,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  message.kind == 'voice'
                                      ? 'Голосовое сообщение'
                                      : message.attachmentName,
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  message.kind == 'voice'
                                      ? '${(message.voiceDurationMs / 1000).round()} с · ${formatBytes(message.attachmentSize)}'
                                      : formatBytes(message.attachmentSize),
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: scheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  if (message.body.trim().isNotEmpty) ...<Widget>[
                    const SizedBox(height: 10),
                    SelectableText(
                      message.body,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ],
                  if (message.reaction.isNotEmpty) ...<Widget>[
                    const SizedBox(height: 8),
                    Text(
                      message.reaction,
                      style: const TextStyle(fontSize: 18),
                    ),
                  ],
                  if (message.isPinned) ...<Widget>[
                    const SizedBox(height: 8),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.push_pin_rounded,
                          size: 16,
                          color: scheme.primary,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          'Закреплено',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.primary,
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
            if (message.kind != 'system')
              TextButton.icon(
                onPressed: () => Navigator.of(dialogContext).pop('reply'),
                icon: const Icon(Icons.reply_rounded, size: 18),
                label: const Text('Ответить'),
              ),
            TextButton.icon(
              onPressed: () => Navigator.of(dialogContext).pop('pin'),
              icon: Icon(
                message.isPinned
                    ? Icons.push_pin_outlined
                    : Icons.push_pin_rounded,
                size: 18,
              ),
              label: Text(message.isPinned ? 'Открепить' : 'Закрепить'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    );
    if (!mounted || action == null) {
      return;
    }
    if (action == 'reply') {
      _startReply(message);
    } else if (action == 'pin') {
      await _togglePin(message);
    }
  }

  Future<void> _openAttachmentsGallery() async {
    final selected = await showDialog<ChatMessageRow>(
      context: context,
      builder: (dialogContext) => _AttachmentsGalleryDialog(
        groupId: _activeGroupId,
        personalOnly: _isPersonalConversation,
        onOpen: (message) => unawaited(_openAttachment(message)),
        onSave: (message) => unawaited(_saveAttachment(message)),
      ),
    );
    if (selected != null && mounted) {
      await _handleOpenMessage(selected);
    }
  }

  void _afterSendResult(ChatMessageRow message) {
    if (!mounted) {
      return;
    }
    if (message.status == 'pending') {
      _snack(
        'Сообщение в очереди — отправится автоматически при подключении к устройству.',
      );
    } else if (message.status == 'failed') {
      _snack('Не удалось отправить — нажмите «Повторить» в сообщении.');
    }
    _scrollToBottom();
  }

  Future<void> _send() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _sending) {
      return;
    }
    setState(() => _sending = true);
    try {
      final services = ref.read(appServicesProvider);
      final reply = _replyTo;
      final message = await services.chat.sendMessage(
        text,
        replyToId: reply?.id ?? '',
        replyPreview: reply == null ? '' : _previewOf(reply),
        groupId: _selectedGroupId,
      );
      if (!mounted) {
        return;
      }
      _controller.clear();
      unawaited(services.chat.sendTyping(false, groupId: _selectedGroupId));
      setState(() => _replyTo = null);
      _focusNode.requestFocus();
      _afterSendResult(message);
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить сообщение: $error');
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _pickAttachment() async {
    if (_sending || _recording) {
      return;
    }
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: 'Выберите файл для отправки в чат',
      );
      if (file == null || !mounted) {
        return;
      }
      final path = file.path;
      if (path == null || path.isEmpty) {
        _snack('Не удалось получить путь к выбранному файлу');
        return;
      }
      final caption = _controller.text.trim();
      final reply = _replyTo;
      setState(() => _sending = true);
      final services = ref.read(appServicesProvider);
      final lowerPath = path.toLowerCase();
      final isVideo =
          lowerPath.endsWith('.mp4') ||
          lowerPath.endsWith('.mov') ||
          lowerPath.endsWith('.webm') ||
          lowerPath.endsWith('.mkv') ||
          lowerPath.endsWith('.m4v') ||
          lowerPath.endsWith('.3gp');
      final ChatMessageRow message;
      if (isVideo) {
        message = await services.chat.sendVideoMessage(
          path,
          caption: caption,
          replyToId: reply?.id ?? '',
          replyPreview: reply == null ? '' : _previewOf(reply),
          groupId: _selectedGroupId,
        );
      } else {
        message = await services.chat.sendAttachment(
          path,
          caption: caption,
          replyToId: reply?.id ?? '',
          replyPreview: reply == null ? '' : _previewOf(reply),
          groupId: _selectedGroupId,
        );
      }
      if (!mounted) {
        return;
      }
      _controller.clear();
      unawaited(services.chat.sendTyping(false, groupId: _selectedGroupId));
      setState(() => _replyTo = null);
      _afterSendResult(message);
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить вложение: $error');
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _toggleRecording() async {
    if (_sending) {
      return;
    }
    if (_recording) {
      await _stopAndSendVoice();
      return;
    }
    try {
      if (!await _recorder.hasPermission()) {
        _snack('Нет разрешения на запись с микрофона.');
        return;
      }
      Directory tempDir;
      try {
        tempDir = await getTemporaryDirectory();
      } catch (_) {
        tempDir = Directory.systemTemp;
      }
      final isWindows = !Platform.isAndroid && Platform.isWindows;
      final extension = isWindows ? 'wav' : 'm4a';
      final path = p.join(
        tempDir.path,
        'lan_sync_voice_${DateTime.now().millisecondsSinceEpoch}.$extension',
      );
      await _recorder.start(
        RecordConfig(
          encoder: isWindows ? AudioEncoder.wav : AudioEncoder.aacLc,
          bitRate: 96000,
          sampleRate: 44100,
        ),
        path: path,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _recording = true;
        _recordStartedAt = DateTime.now();
        _recordElapsedMs = 0;
      });
      _recordTimer?.cancel();
      _recordTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || _recordStartedAt == null) {
          return;
        }
        setState(() {
          _recordElapsedMs = DateTime.now()
              .difference(_recordStartedAt!)
              .inMilliseconds;
        });
      });
    } catch (error) {
      _snack('Не удалось начать запись: $error');
    }
  }

  Future<void> _stopAndSendVoice() async {
    _recordTimer?.cancel();
    _recordTimer = null;
    final startedAt = _recordStartedAt;
    final elapsed = startedAt == null
        ? 0
        : DateTime.now().difference(startedAt).inMilliseconds;
    setState(() {
      _recording = false;
      _recordStartedAt = null;
      _recordElapsedMs = 0;
    });
    String? path;
    try {
      path = await _recorder.stop();
    } catch (error) {
      _snack('Не удалось завершить запись: $error');
      return;
    }
    if (path == null || path.isEmpty) {
      _snack('Запись не создана.');
      return;
    }
    if (elapsed < 600) {
      try {
        await File(path).delete();
      } catch (_) {}
      _snack('Слишком короткое голосовое сообщение.');
      return;
    }
    final reply = _replyTo;
    if (!mounted) {
      return;
    }
    setState(() => _sending = true);
    try {
      final services = ref.read(appServicesProvider);
      final message = await services.chat.sendVoice(
        path,
        durationMs: elapsed,
        groupId: _selectedGroupId,
        replyToId: reply?.id ?? '',
        replyPreview: reply == null ? '' : _previewOf(reply),
      );
      if (mounted) {
        unawaited(services.chat.sendTyping(false, groupId: _selectedGroupId));
        setState(() => _replyTo = null);
        _afterSendResult(message);
      }
    } on ChatException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось отправить голосовое сообщение: $error');
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  Future<void> _retry(ChatMessageRow message) async {
    try {
      await ref.read(appServicesProvider).chat.retryMessage(message.id);
    } catch (error) {
      _snack('Не удалось повторить отправку: $error');
    }
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scrollController.hasClients) {
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeOut,
        );
      }
    });
  }

  Future<void> _clearHistory() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Очистить историю чата?'),
        content: Text(
          _selectedGroupId.isEmpty
              ? 'Все сообщения личных чатов на этом устройстве будут удалены. На сопряжённом устройстве история сохранится.'
              : 'Все сообщения этой группы на этом устройстве будут удалены. У других участников история сохранится.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Очистить'),
          ),
        ],
      ),
    );
    if (confirmed != true) {
      return;
    }
    final services = ref.read(appServicesProvider);
    try {
      if (_selectedGroupId.isEmpty) {
        await services.chat.clearHistory();
      } else {
        await services.db.deleteGroupChatMessages(_selectedGroupId);
      }
      final pins = await services.chat.loadPinnedThreads();
      if (mounted) {
        _searchDebounce?.cancel();
        _searchToken++;
        setState(() {
          _pinnedThreads = pins;
          _messages = const <ChatMessageRow>[];
          _pinnedMessages = const <ChatMessageRow>[];
          _totalCount = 0;
          _hasMoreOlder = false;
          _oldestCursor = null;
          _messageKeys.clear();
          _highlightedMessageId = null;
          _resetSearchState();
        });
      }
      unawaited(_reloadConversation(showLoading: false));
      _snack('История чата очищена.');
    } catch (error) {
      _snack('Не удалось очистить историю: $error');
    }
  }

  String _exportStamp(DateTime now) {
    return now
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-')
        .substring(0, 19);
  }

  Future<void> _exportChat() async {
    final services = ref.read(appServicesProvider);
    final selectedGroupId = _selectedGroupId;
    List<ChatMessageRow> conversationMessages;
    List<ChatGroup> groups;
    try {
      conversationMessages = await services.chat.loadAllConversationMessages(
        groupId: selectedGroupId,
      );
      groups = _groups.isNotEmpty ? _groups : await services.chat.loadGroups();
    } catch (error) {
      _snack('Не удалось загрузить историю для экспорта: $error');
      return;
    }
    if (!mounted) {
      return;
    }
    final selectedGroup = selectedGroupId.isEmpty
        ? null
        : groups.where((group) => group.id == selectedGroupId).firstOrNull;
    final title = selectedGroup == null
        ? 'LAN Sync — LAN-чат'
        : 'LAN Sync — группа «${selectedGroup.name}»';
    final transcript = LanChatService.buildChatTranscript(
      conversationMessages,
      title: title,
    );
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final maxWidth = (MediaQuery.sizeOf(dialogContext).width - 64)
            .clamp(240.0, 560.0)
            .toDouble();
        return AlertDialog(
          insetPadding: const EdgeInsets.symmetric(
            horizontal: 16,
            vertical: 24,
          ),
          icon: const Icon(Icons.ios_share_rounded),
          title: const Text('Экспорт переписки'),
          content: SizedBox(
            width: maxWidth,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 280),
                    child: SingleChildScrollView(
                      child: SelectableText(transcript),
                    ),
                  ),
                  const SizedBox(height: 12),
                  OutlinedButton.icon(
                    onPressed: () async {
                      try {
                        await Clipboard.setData(
                          ClipboardData(text: transcript),
                        );
                        if (!mounted) {
                          return;
                        }
                        _snack('Переписка скопирована в буфер обмена');
                      } catch (error) {
                        if (mounted) {
                          _snack('Не удалось скопировать переписку: $error');
                        }
                      }
                    },
                    icon: const Icon(Icons.copy_rounded, size: 18),
                    label: const Text('Копировать текст'),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: () async {
                      try {
                        final stamp = _exportStamp(DateTime.now());
                        final uri = await FilePicker.saveFile(
                          dialogTitle: dialogContext.tr('Сохранить переписку'),
                          fileName: 'lan_sync_chat_$stamp.txt',
                          bytes: Uint8List.fromList(utf8.encode(transcript)),
                          mimeType: 'text/plain',
                        );
                        if (uri == null || !mounted) {
                          return;
                        }
                        _snack('Переписка сохранена: $uri');
                      } catch (error) {
                        if (mounted) {
                          _snack('Не удалось сохранить переписку: $error');
                        }
                      }
                    },
                    icon: const Icon(Icons.save_alt_rounded, size: 18),
                    label: const Text('Сохранить .txt'),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.tonalIcon(
                    onPressed: () {
                      Navigator.of(dialogContext).pop();
                      unawaited(
                        _exportEncryptedChat(
                          messages: conversationMessages,
                          title: title,
                          groupId: selectedGroupId,
                        ),
                      );
                    },
                    style: FilledButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 10,
                      ),
                    ),
                    icon: const Icon(Icons.lock_outline_rounded, size: 18),
                    label: const Text(
                      'Сохранить зашифрованный .lsyncchat',
                      textAlign: TextAlign.center,
                      softWrap: true,
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _exportEncryptedChat({
    required List<ChatMessageRow> messages,
    required String title,
    required String groupId,
  }) async {
    final passphrase = await showDialog<String>(
      context: context,
      builder: (_) => const _ChatExportPassphraseDialog(),
    );
    if (passphrase == null || !mounted) {
      return;
    }
    final services = ref.read(appServicesProvider);
    try {
      final export = ChatExportService(crypto: services.crypto);
      final envelope = await export.encryptChatExport(
        messages: messages,
        passphrase: passphrase,
        title: title,
        groupId: groupId,
      );
      if (!mounted) {
        return;
      }
      final stamp = _exportStamp(DateTime.now());
      final uri = await FilePicker.saveFile(
        dialogTitle: context.tr('Сохранить зашифрованный экспорт переписки'),
        fileName: 'lan_sync_chat_$stamp.lsyncchat',
        bytes: Uint8List.fromList(utf8.encode(envelope)),
        mimeType: 'application/octet-stream',
      );
      if (uri == null || !mounted) {
        return;
      }
      _snack('Зашифрованная переписка сохранена: $uri');
    } on ChatExportException catch (error) {
      _snack(error.message);
    } catch (error) {
      _snack('Не удалось сохранить зашифрованную переписку: $error');
    }
  }

  String _formatVoiceDuration(int millis) {
    final totalSeconds = (millis / 1000).round();
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Widget _buildSearchFilters(BuildContext context) {
    const filters = <(_ChatSearchFilter, String)>[
      (_ChatSearchFilter.all, 'Все'),
      (_ChatSearchFilter.text, 'Текст'),
      (_ChatSearchFilter.attachments, 'Вложения'),
      (_ChatSearchFilter.voice, 'Голосовые'),
      (_ChatSearchFilter.pinned, 'Закреплённые'),
    ];
    final showAdvanced =
        _searchQuery.trim().isNotEmpty ||
        _searchFilter != _ChatSearchFilter.all ||
        _periodFilter != _ChatPeriodFilter.all ||
        _senderFilter.isNotEmpty;
    final chips = <Widget>[
      for (final entry in filters)
        ChoiceChip(
          label: Text(entry.$2),
          selected: _searchFilter == entry.$1,
          visualDensity: VisualDensity.compact,
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          onSelected: (_) => _setSearchFilter(entry.$1),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth < 360) {
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Row(
                  children: <Widget>[
                    for (final chip in chips)
                      Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: chip,
                      ),
                  ],
                ),
              );
            }
            return Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Wrap(spacing: 6, runSpacing: 4, children: chips),
            );
          },
        ),
        if (showAdvanced)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Wrap(
              spacing: 10,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: <Widget>[
                DropdownButton<_ChatPeriodFilter>(
                  value: _periodFilter,
                  isDense: true,
                  underline: const SizedBox.shrink(),
                  items: const <DropdownMenuItem<_ChatPeriodFilter>>[
                    DropdownMenuItem(
                      value: _ChatPeriodFilter.all,
                      child: Text('За всё время'),
                    ),
                    DropdownMenuItem(
                      value: _ChatPeriodFilter.today,
                      child: Text('Сегодня'),
                    ),
                    DropdownMenuItem(
                      value: _ChatPeriodFilter.week,
                      child: Text('7 дней'),
                    ),
                    DropdownMenuItem(
                      value: _ChatPeriodFilter.month,
                      child: Text('30 дней'),
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      _setPeriodFilter(value);
                    }
                  },
                ),
                if (_senders.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 180),
                    child: DropdownButton<String>(
                      value: _senders.contains(_senderFilter)
                          ? _senderFilter
                          : '',
                      isDense: true,
                      isExpanded: true,
                      underline: const SizedBox.shrink(),
                      items: <DropdownMenuItem<String>>[
                        const DropdownMenuItem<String>(
                          value: '',
                          child: Text(
                            'Все отправители',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        for (final sender in _senders)
                          DropdownMenuItem<String>(
                            value: sender,
                            child: Text(
                              sender.isEmpty ? 'Без имени' : sender,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (value) => _setSenderFilter(value ?? ''),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildPinnedBanner(BuildContext context) {
    if (_pinnedMessages.isEmpty) {
      return const SizedBox.shrink();
    }
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final latest = _pinnedMessages.first;
    final sender = latest.outgoing
        ? 'Вы'
        : (latest.senderName.trim().isEmpty
              ? 'Собеседник'
              : latest.senderName.trim());
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 4),
      child: Material(
        color: scheme.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => unawaited(_showPinnedMessages()),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: <Widget>[
                Icon(
                  Icons.push_pin_rounded,
                  size: 18,
                  color: scheme.onSecondaryContainer,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        _pinnedMessages.length == 1
                            ? 'Закреплённое сообщение'
                            : 'Закреплённые сообщения: ${_pinnedMessages.length}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '$sender: ${_chatMessagePreview(latest)}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: scheme.onSecondaryContainer,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: scheme.onSecondaryContainer,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPaginationHeader(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: <Widget>[
          Text(
            'Показано ${_messages.length} из $_totalCount',
            style: theme.textTheme.labelSmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (_loadingOlder)
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          else if (_hasMoreOlder)
            TextButton(
              onPressed: () => unawaited(_loadOlderOrShowError()),
              style: TextButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(48, 36),
              ),
              child: const Text('Загрузить ещё'),
            ),
        ],
      ),
    );
  }

  Widget _buildSearchResults(
    BuildContext context,
    List<ChatMessageRow> results, {
    required bool usingLocal,
  }) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_searchError != null && _searchResults == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 44, color: scheme.error),
              const SizedBox(height: 10),
              Text(
                'Ошибка поиска: $_searchError',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_runSearch()),
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (results.isEmpty) {
      if (_searchLoading && usingLocal) {
        return const Center(child: CircularProgressIndicator());
      }
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.search_off_rounded,
                size: 52,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 12),
              Text(
                _searchEmptyText(),
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      );
    }
    final hasServerResults =
        _searchResults != null && _searchResultsKey == _searchKey;
    return Column(
      children: <Widget>[
        if (_searchLoading) const LinearProgressIndicator(minHeight: 2),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 2),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  hasServerResults
                      ? 'Найдено: $_searchTotal'
                      : 'Поиск по истории…',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: ListView.separated(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            itemCount:
                results.length + ((hasServerResults && _searchHasMore) ? 1 : 0),
            separatorBuilder: (_, _) => const Divider(height: 1),
            itemBuilder: (context, index) {
              if (index >= results.length) {
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Center(
                    child: _searchLoadingMore
                        ? const SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : OutlinedButton.icon(
                            onPressed: () =>
                                unawaited(_runSearch(loadMore: true)),
                            icon: const Icon(
                              Icons.expand_more_rounded,
                              size: 18,
                            ),
                            label: const Text('Показать ещё'),
                          ),
                  ),
                );
              }
              final message = results[index];
              return _SearchResultTile(
                message: message,
                query: _searchQuery.trim(),
                onTap: () => unawaited(_handleOpenMessage(message)),
              );
            },
          ),
        ),
      ],
    );
  }

  String _searchEmptyText() {
    final query = _searchQuery.trim();
    if (query.isNotEmpty) {
      return 'Сообщений по запросу «$query» не найдено.';
    }
    return 'Ничего не найдено по выбранным фильтрам.';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final services = ref.read(appServicesProvider);
    ref.listen(chatMessagesProvider, (previous, next) {
      final data = next.asData?.value;
      if (data != null && data.isNotEmpty && !data.last.outgoing) {
        unawaited(services.db.setKv(KvKeys.chatUnread, '0'));
        unawaited(services.chat.markIncomingRead());
      }
      _onChatDataChanged();
    });
    final selectedGroup = _selectedGroupId.isEmpty
        ? null
        : _groups.where((group) => group.id == _selectedGroupId).firstOrNull;
    final reversed = _messages.reversed.toList(growable: false);
    final searchActive = _hasActiveSearch;
    final usingLocalSearch =
        _searchResults == null || _searchResultsKey != _searchKey;
    final searchResults = searchActive
        ? (usingLocalSearch
              ? _localSearchFallback()
              : _searchResults ?? const <ChatMessageRow>[])
        : const <ChatMessageRow>[];
    final pinnedThreadKeys = <String>{
      for (final pin in _pinnedThreads) pin.threadKey,
    };
    final currentThreadKey = _currentThreadKey;
    final currentThreadPinned = pinnedThreadKeys.contains(currentThreadKey);
    final sortedGroups = List<ChatGroup>.of(_groups);
    sortedGroups.sort((a, b) {
      final pinA = _pinnedThreads
          .where((pin) => pin.threadKey == ChatThreadKey.group(a.id))
          .firstOrNull;
      final pinB = _pinnedThreads
          .where((pin) => pin.threadKey == ChatThreadKey.group(b.id))
          .firstOrNull;
      if (pinA != null && pinB != null) {
        final byPinned = pinB.pinnedAt.compareTo(pinA.pinnedAt);
        if (byPinned != 0) {
          return byPinned;
        }
      } else if (pinA != null) {
        return -1;
      } else if (pinB != null) {
        return 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    final activeConnection = services.engine.activeConnection;
    final hasConnection = activeConnection != null;
    final remoteDeviceId = activeConnection?.remoteDeviceId ?? '';
    final remotePresence =
        _remotePresence ?? services.chat.remotePresenceFor(remoteDeviceId);
    final typingEvent = _remoteTyping;
    final typingActive =
        typingEvent != null &&
        typingEvent.typing &&
        typingEvent.expiresAt.isAfter(DateTime.now().toUtc()) &&
        (selectedGroup == null
            ? (remoteDeviceId.isEmpty || typingEvent.peerId == remoteDeviceId)
            : selectedGroup.memberIds.contains(typingEvent.peerId));
    final typingName = (typingEvent?.senderName ?? '').trim();
    final typingLabel = typingActive
        ? '${typingName.isEmpty ? 'Собеседник' : typingName} печатает…'
        : null;
    // При открытой экранной клавиатуре сворачиваем большую шапку чата, чтобы
    // поле ввода и кнопка «Отправить» гарантированно оставались видимыми.
    final keyboardVisible = _keyboardVisible;

    Widget headerAction(
      IconData icon,
      String tooltip,
      VoidCallback? onPressed,
    ) {
      return IconButton(
        tooltip: context.tr(tooltip),
        visualDensity: VisualDensity.compact,
        constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
        padding: const EdgeInsets.all(8),
        onPressed: onPressed,
        icon: Icon(icon, size: 21),
      );
    }

    final headerTitle = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          selectedGroup == null
              ? 'LAN-чат с сопряжёнными устройствами'
              : 'Группа «${selectedGroup.name}»',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          selectedGroup == null
              ? (hasConnection
                    ? 'Защищённое E2EE-соединение активно. Текст, голосовые и вложения доставляются мгновенно.'
                    : 'Сообщения можно писать офлайн — они уйдут из очереди при подключении к сопряжённому устройству.')
              : 'Участников: ${selectedGroup.memberIds.length} · сообщения рассылаются каждому по E2EE-каналу.',
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (typingLabel != null) ...<Widget>[
          const SizedBox(height: 4),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.edit_rounded, size: 14, color: scheme.primary),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  typingLabel,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ],
      ],
    );

    final hasVideoCall = ref.read(appServicesProvider).videoCall != null;
    final headerActions = <Widget>[
      if (selectedGroup == null)
        headerAction(Icons.call_rounded, 'Позвонить', _startVoiceCall),
      if (selectedGroup == null && hasVideoCall)
        headerAction(Icons.videocam_rounded, 'Видеозвонок', _startVideoCall),
      if (selectedGroup != null)
        headerAction(Icons.key_rounded, 'Групповые ключи', _openGroupKeys),
      headerAction(
        Icons.phone_in_talk_outlined,
        'Журнал звонков',
        _showCallHistory,
      ),
      if (hasVideoCall)
        headerAction(
          Icons.video_call_outlined,
          'История видеозвонков',
          _showVideoCallHistory,
        ),
      headerAction(
        Icons.notifications_active_outlined,
        'История уведомлений',
        _showNotificationHistory,
      ),
      headerAction(
        Icons.photo_library_outlined,
        'Галерея вложений',
        _openAttachmentsGallery,
      ),
      headerAction(Icons.ios_share_rounded, 'Экспорт переписки', _exportChat),
      headerAction(
        Icons.delete_sweep_outlined,
        'Очистить',
        _messages.isEmpty && _totalCount == 0 ? null : _clearHistory,
      ),
    ];

    return Column(
      children: <Widget>[
        if (!keyboardVisible)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Card(
              margin: EdgeInsets.zero,
              child: Padding(
                padding: const EdgeInsets.all(14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    LayoutBuilder(
                      builder: (context, headerConstraints) {
                        // На телефоне и планшете (<720) действия уводим под
                        // заголовок: иначе длинный заголовок сжимается в узкий
                        // столбец и превращается в «вертикальный» текст.
                        final compactHeader = headerConstraints.maxWidth < 720;
                        if (compactHeader) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Padding(
                                    padding: const EdgeInsets.only(top: 2),
                                    child: Icon(
                                      hasConnection
                                          ? Icons.lock_rounded
                                          : Icons.lock_open_rounded,
                                      color: hasConnection
                                          ? scheme.primary
                                          : scheme.onSurfaceVariant,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(child: headerTitle),
                                ],
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 2,
                                runSpacing: 2,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: headerActions,
                              ),
                            ],
                          );
                        }
                        return Row(
                          children: <Widget>[
                            Icon(
                              hasConnection
                                  ? Icons.lock_rounded
                                  : Icons.lock_open_rounded,
                              color: hasConnection
                                  ? scheme.primary
                                  : scheme.onSurfaceVariant,
                            ),
                            const SizedBox(width: 10),
                            Expanded(child: headerTitle),
                            ...headerActions,
                          ],
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 260),
                          child: DropdownButton<String>(
                            value: _selectedGroupId,
                            isExpanded: true,
                            underline: const SizedBox.shrink(),
                            items: <DropdownMenuItem<String>>[
                              DropdownMenuItem<String>(
                                value: '',
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    if (pinnedThreadKeys.contains(
                                      ChatThreadKey.directAll,
                                    ))
                                      const Padding(
                                        padding: EdgeInsets.only(right: 4),
                                        child: Icon(
                                          Icons.push_pin_rounded,
                                          size: 16,
                                        ),
                                      ),
                                    const Flexible(
                                      child: Text(
                                        'Личный чат',
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              for (final group in sortedGroups)
                                DropdownMenuItem<String>(
                                  value: group.id,
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: <Widget>[
                                      if (pinnedThreadKeys.contains(
                                        ChatThreadKey.group(group.id),
                                      ))
                                        const Padding(
                                          padding: EdgeInsets.only(right: 4),
                                          child: Icon(
                                            Icons.push_pin_rounded,
                                            size: 16,
                                          ),
                                        ),
                                      Flexible(
                                        child: Text(
                                          'Группа: ${group.name}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                            onChanged: (value) {
                              _selectConversation(value ?? '');
                            },
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _toggleThreadPin,
                          icon: Icon(
                            currentThreadPinned
                                ? Icons.push_pin_rounded
                                : Icons.push_pin_outlined,
                            size: 18,
                          ),
                          label: Text(
                            currentThreadPinned
                                ? 'Открепить чат'
                                : 'Закрепить чат',
                          ),
                        ),
                        OutlinedButton.icon(
                          onPressed: _createGroup,
                          icon: const Icon(Icons.group_add_rounded, size: 18),
                          label: const Text('Новая группа'),
                        ),
                        if (selectedGroup != null)
                          OutlinedButton.icon(
                            onPressed: () =>
                                unawaited(_manageSelectedGroup(selectedGroup)),
                            icon: const Icon(
                              Icons.manage_accounts_outlined,
                              size: 18,
                            ),
                            label: const Text('Управление группой'),
                          ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 10,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        ActionChip(
                          avatar: const Icon(Icons.mood_rounded, size: 16),
                          label: Text('Вы: ${_localPresence.label}'),
                          onPressed: _setStatus,
                        ),
                        if (hasConnection)
                          Chip(
                            avatar: const Icon(
                              Icons.person_pin_circle_outlined,
                              size: 16,
                            ),
                            label: Text(
                              'Собеседник: ${remotePresence?.label ?? 'статус неизвестен'}',
                            ),
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
          child: TextField(
            controller: _searchController,
            onChanged: _onSearchChanged,
            decoration: InputDecoration(
              labelText: context.tr('Поиск по сообщениям и вложениям'),
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _searchQuery.isEmpty && !_hasActiveSearch
                  ? null
                  : IconButton(
                      tooltip: context.tr('Очистить'),
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: _clearSearch,
                    ),
            ),
          ),
        ),
        _buildSearchFilters(context),
        const SizedBox(height: 6),
        if (!searchActive && !_loadingInitial && _messages.isNotEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: _buildPaginationHeader(context),
          ),
        if (!searchActive) _buildPinnedBanner(context),
        Expanded(
          child: _loadError != null && _messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.error_outline_rounded,
                          size: 44,
                          color: scheme.error,
                        ),
                        const SizedBox(height: 10),
                        Text(
                          'Ошибка загрузки чата: $_loadError',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: () => unawaited(_reloadConversation()),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                )
              : _loadingInitial && _messages.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : searchActive
              ? _buildSearchResults(
                  context,
                  searchResults,
                  usingLocal: usingLocalSearch,
                )
              : _messages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          Icons.forum_outlined,
                          size: 52,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'Пока нет сообщений. Напишите первое сообщение — оно придёт по E2EE-каналу.',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ],
                    ),
                  ),
                )
              : ListView.builder(
                  controller: _scrollController,
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
                  itemCount: reversed.length,
                  itemBuilder: (context, index) {
                    final message = reversed[index];
                    if (message.kind == 'system') {
                      return _SystemMessageTile(message: message);
                    }
                    return _ChatBubble(
                      key: _messageKeyFor(message.id),
                      message: message,
                      isPinned: message.isPinned,
                      highlighted: _highlightedMessageId == message.id,
                      showSenderName:
                          selectedGroup != null && !message.outgoing,
                      onTogglePin: () => unawaited(_togglePin(message)),
                      onRetry:
                          message.outgoing &&
                              (message.status == 'failed' ||
                                  message.status == 'pending')
                          ? () => unawaited(_retry(message))
                          : null,
                      onDelete: () => unawaited(_confirmDelete(message)),
                      onReply: () => _startReply(message),
                      onReact: () => unawaited(_react(message)),
                      onForward:
                          message.body.trim().isNotEmpty ||
                              message.attachmentName.isNotEmpty
                          ? () => unawaited(_forwardMessage(message))
                          : null,
                      onSaveAttachment:
                          message.attachmentName.isNotEmpty &&
                              message.attachmentPath.isNotEmpty
                          ? () => unawaited(_saveAttachment(message))
                          : null,
                      onOpenAttachment:
                          message.attachmentName.isNotEmpty &&
                              message.attachmentPath.isNotEmpty
                          ? () => unawaited(_openAttachment(message))
                          : null,
                      onEdit:
                          message.outgoing &&
                              message.deletedAt == null &&
                              message.kind == 'text' &&
                              message.attachmentName.isEmpty &&
                              message.body.isNotEmpty
                          ? () => unawaited(_editMessage(message))
                          : null,
                      onThread: message.deletedAt == null
                          ? () => _openThread(message)
                          : null,
                      onHistory: () => _openMessageHistory(message),
                    );
                  },
                ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (_replyTo != null)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                      border: Border(
                        left: BorderSide(color: scheme.primary, width: 3),
                      ),
                    ),
                    child: Row(
                      children: <Widget>[
                        const Icon(Icons.reply_rounded, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: <Widget>[
                              Text(
                                'Ответ для ${_replyTo!.senderName.isEmpty ? 'собеседника' : _replyTo!.senderName}',
                                style: theme.textTheme.labelSmall?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              Text(
                                _previewOf(_replyTo!),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.bodySmall,
                              ),
                            ],
                          ),
                        ),
                        IconButton(
                          tooltip: context.tr('Отменить ответ'),
                          visualDensity: VisualDensity.compact,
                          onPressed: () => setState(() => _replyTo = null),
                          icon: const Icon(Icons.close_rounded, size: 18),
                        ),
                      ],
                    ),
                  ),
                if (_recording)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Row(
                      children: <Widget>[
                        Icon(
                          Icons.fiber_manual_record_rounded,
                          color: scheme.error,
                          size: 16,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            'Запись голосового сообщения… ${_formatVoiceDuration(_recordElapsedMs)}',
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: scheme.error,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                LayoutBuilder(
                  builder: (context, composerConstraints) {
                    final compactComposer = composerConstraints.maxWidth < 560;
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: <Widget>[
                        IconButton.filledTonal(
                          tooltip: context.tr('Прикрепить файл'),
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          onPressed: _sending || _recording
                              ? null
                              : _pickAttachment,
                          icon: const Icon(Icons.attach_file_rounded, size: 21),
                        ),
                        const SizedBox(width: 4),
                        IconButton.filledTonal(
                          tooltip: _recording
                              ? 'Остановить и отправить'
                              : 'Записать голосовое',
                          visualDensity: VisualDensity.compact,
                          constraints: const BoxConstraints(
                            minWidth: 44,
                            minHeight: 44,
                          ),
                          onPressed: _sending ? null : _toggleRecording,
                          style: _recording
                              ? IconButton.styleFrom(
                                  backgroundColor: scheme.errorContainer,
                                  foregroundColor: scheme.onErrorContainer,
                                )
                              : null,
                          icon: Icon(
                            _recording ? Icons.stop_rounded : Icons.mic_rounded,
                            size: 21,
                          ),
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: TextField(
                            controller: _controller,
                            focusNode: _focusNode,
                            minLines: 1,
                            maxLines: 4,
                            textInputAction: TextInputAction.send,
                            onChanged: (value) {
                              unawaited(
                                services.chat.sendTyping(
                                  value.trim().isNotEmpty,
                                  groupId: _selectedGroupId,
                                ),
                              );
                            },
                            onSubmitted: (_) => unawaited(_send()),
                            decoration: InputDecoration(
                              labelText: context.tr('Сообщение…'),
                              // На телефоне не тратим ширину поля на иконку,
                              // чтобы текст и кнопка отправки не сжимались.
                              prefixIcon: compactComposer
                                  ? null
                                  : const Icon(
                                      Icons.chat_bubble_outline_rounded,
                                    ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        if (compactComposer)
                          IconButton.filled(
                            tooltip: context.tr('Отправить'),
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 44,
                              minHeight: 44,
                            ),
                            onPressed: _sending || _recording ? null : _send,
                            icon: Icon(
                              _sending
                                  ? Icons.hourglass_top_rounded
                                  : Icons.send_rounded,
                              size: 21,
                            ),
                          )
                        else
                          FilledButton.icon(
                            onPressed: _sending || _recording ? null : _send,
                            icon: Icon(
                              _sending
                                  ? Icons.hourglass_top_rounded
                                  : Icons.send_rounded,
                            ),
                            label: const Text('Отправить'),
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ChatBubble extends StatefulWidget {
  const _ChatBubble({
    super.key,
    required this.message,
    this.onRetry,
    this.onDelete,
    this.onReply,
    this.onReact,
    this.onForward,
    this.onSaveAttachment,
    this.onOpenAttachment,
    this.onEdit,
    this.onTogglePin,
    this.onThread,
    this.onHistory,
    this.isPinned = false,
    this.highlighted = false,
    this.showSenderName = false,
  });

  final ChatMessageRow message;
  final VoidCallback? onRetry;
  final VoidCallback? onDelete;
  final VoidCallback? onReply;
  final VoidCallback? onReact;
  final VoidCallback? onForward;
  final VoidCallback? onSaveAttachment;
  final VoidCallback? onOpenAttachment;
  final VoidCallback? onEdit;
  final VoidCallback? onTogglePin;
  final VoidCallback? onThread;
  final VoidCallback? onHistory;
  final bool isPinned;
  final bool highlighted;
  final bool showSenderName;

  @override
  State<_ChatBubble> createState() => _ChatBubbleState();
}

class _ChatBubbleState extends State<_ChatBubble> {
  AudioPlayer? _player;
  StreamSubscription<void>? _completeSubscription;
  bool _playingAudio = false;
  bool _localImageExists = false;
  String _checkedImagePath = '';

  @override
  void initState() {
    super.initState();
    unawaited(_refreshImageAvailability());
  }

  @override
  void didUpdateWidget(covariant _ChatBubble oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.attachmentPath != widget.message.attachmentPath) {
      unawaited(_refreshImageAvailability());
    }
  }

  /// Асинхронно проверяет наличие локального файла вложения (без синхронного
  /// `existsSync` в build, который блокирует кадр на сетевых дисках).
  Future<void> _refreshImageAvailability() async {
    final path = widget.message.attachmentPath;
    if (path == _checkedImagePath) {
      return;
    }
    _checkedImagePath = path;
    var exists = false;
    if (path.isNotEmpty) {
      try {
        exists = await File(path).exists();
      } catch (_) {
        exists = false;
      }
    }
    if (!mounted || exists == _localImageExists) {
      return;
    }
    setState(() => _localImageExists = exists);
  }

  @override
  void dispose() {
    unawaited(_completeSubscription?.cancel());
    final player = _player;
    if (player != null) {
      unawaited(player.stop());
      unawaited(player.dispose());
    }
    super.dispose();
  }

  bool _isAudioName(String name) {
    final lower = name.toLowerCase();
    return lower.endsWith('.mp3') ||
        lower.endsWith('.m4a') ||
        lower.endsWith('.aac') ||
        lower.endsWith('.wav') ||
        lower.endsWith('.ogg') ||
        lower.endsWith('.opus') ||
        lower.endsWith('.flac');
  }

  Future<void> _toggleAudio(ChatMessageRow message) async {
    final path = message.attachmentPath;
    if (path.isEmpty || !File(path).existsSync()) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('Аудиофайл ещё не получен или отсутствует.'),
            ),
          );
      }
      return;
    }
    try {
      var player = _player;
      if (player == null) {
        player = AudioPlayer();
        _player = player;
        _completeSubscription = player.onPlayerComplete.listen((_) {
          if (mounted) {
            setState(() => _playingAudio = false);
          }
        });
      }
      if (_playingAudio) {
        await player.pause();
        if (mounted) {
          setState(() => _playingAudio = false);
        }
      } else {
        await player.play(DeviceFileSource(path));
        if (mounted) {
          setState(() => _playingAudio = true);
        }
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(content: Text('Не удалось воспроизвести аудио: $error')),
          );
      }
    }
  }

  String _formatVoiceDuration(int millis) {
    final totalSeconds = (millis / 1000).round();
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final message = widget.message;
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final outgoing = message.outgoing;
    final bubbleColor = outgoing
        ? scheme.primaryContainer
        : scheme.surfaceContainerHighest;
    final textColor = outgoing ? scheme.onPrimaryContainer : scheme.onSurface;
    final status = message.status;
    final pending = outgoing && status == 'pending';
    final failed = outgoing && status == 'failed';
    final isVoice =
        message.kind == 'voice' || _isAudioName(message.attachmentName);
    final attachmentLower = message.attachmentName.toLowerCase();
    final isImageAttachment =
        attachmentLower.endsWith('.jpg') ||
        attachmentLower.endsWith('.jpeg') ||
        attachmentLower.endsWith('.png') ||
        attachmentLower.endsWith('.gif') ||
        attachmentLower.endsWith('.webp') ||
        attachmentLower.endsWith('.bmp');
    final localAttachmentFile = message.attachmentPath.isEmpty
        ? null
        : File(message.attachmentPath);
    final hasLocalImage =
        isImageAttachment &&
        !isVoice &&
        localAttachmentFile != null &&
        _localImageExists;
    var voiceWaveform = const <double>[];
    if (isVoice &&
        message.waveformJson.trim().isNotEmpty &&
        message.waveformJson.trim() != '[]') {
      try {
        voiceWaveform = LanChatService.decodeWaveformJson(message.waveformJson);
      } catch (_) {
        voiceWaveform = const <double>[];
      }
    }
    final isVideoMessage = message.kind == 'video';
    return Align(
      alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: GestureDetector(
          onLongPress: widget.onDelete,
          onSecondaryTap: widget.onDelete,
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              color: bubbleColor,
              borderRadius: BorderRadius.only(
                topLeft: const Radius.circular(16),
                topRight: const Radius.circular(16),
                bottomLeft: Radius.circular(outgoing ? 16 : 4),
                bottomRight: Radius.circular(outgoing ? 4 : 16),
              ),
              border: widget.highlighted
                  ? Border.all(color: scheme.primary, width: 2)
                  : (widget.isPinned
                        ? Border.all(
                            color: scheme.primary.withValues(alpha: 0.45),
                            width: 1.2,
                          )
                        : null),
            ),
            child: Column(
              crossAxisAlignment: outgoing
                  ? CrossAxisAlignment.end
                  : CrossAxisAlignment.start,
              children: <Widget>[
                if (!outgoing &&
                    (widget.showSenderName || message.senderName.isNotEmpty))
                  Text(
                    message.senderName,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.primary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                if (message.deletedAt == null &&
                    message.replyPreview.isNotEmpty)
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 5,
                    ),
                    decoration: BoxDecoration(
                      color: outgoing
                          ? scheme.onPrimaryContainer.withValues(alpha: 0.08)
                          : scheme.surface,
                      borderRadius: BorderRadius.circular(8),
                      border: Border(
                        left: BorderSide(color: scheme.primary, width: 2),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.reply_rounded, size: 14, color: textColor),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            message.replyPreview,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: textColor.withValues(alpha: 0.85),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                if (message.deletedAt == null &&
                    message.attachmentName.isNotEmpty) ...<Widget>[
                  Container(
                    margin: const EdgeInsets.only(bottom: 6),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: outgoing
                          ? scheme.onPrimaryContainer.withValues(alpha: 0.08)
                          : scheme.surface,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        if (isVoice)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              IconButton.filledTonal(
                                tooltip: _playingAudio
                                    ? 'Пауза'
                                    : 'Воспроизвести',
                                onPressed: () =>
                                    unawaited(_toggleAudio(message)),
                                icon: Icon(
                                  _playingAudio
                                      ? Icons.pause_rounded
                                      : Icons.play_arrow_rounded,
                                ),
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: <Widget>[
                                    Text(
                                      'Голосовое сообщение',
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: textColor,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    Text(
                                      '${_formatVoiceDuration(message.voiceDurationMs)} · ${formatBytes(message.attachmentSize)}',
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: textColor.withValues(
                                              alpha: 0.75,
                                            ),
                                          ),
                                    ),
                                    if (voiceWaveform.isNotEmpty) ...<Widget>[
                                      const SizedBox(height: 4),
                                      SizedBox(
                                        width: 160,
                                        height: 22,
                                        child: _VoiceWaveformBars(
                                          values: voiceWaveform,
                                          color: textColor,
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ],
                          )
                        else ...<Widget>[
                          if (hasLocalImage) ...<Widget>[
                            ClipRRect(
                              borderRadius: BorderRadius.circular(8),
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 260,
                                  maxHeight: 190,
                                ),
                                child: Image.file(
                                  localAttachmentFile,
                                  fit: BoxFit.cover,
                                  cacheWidth: 520,
                                  errorBuilder: (context, error, stackTrace) =>
                                      const SizedBox.shrink(),
                                ),
                              ),
                            ),
                            const SizedBox(height: 6),
                          ],
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                isVideoMessage
                                    ? Icons.videocam_rounded
                                    : hasLocalImage
                                    ? Icons.image_outlined
                                    : Icons.attach_file_rounded,
                                size: 18,
                                color: textColor,
                              ),
                              const SizedBox(width: 8),
                              Flexible(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: <Widget>[
                                    Text(
                                      message.attachmentName,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: textColor,
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                    Text(
                                      '${formatBytes(message.attachmentSize)}'
                                      '${message.attachmentPath.isEmpty ? '' : '\n${message.attachmentPath}'}',
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: textColor.withValues(
                                              alpha: 0.75,
                                            ),
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                if (message.deletedAt != null)
                  Text(
                    'Сообщение удалено',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: textColor.withValues(alpha: 0.7),
                      fontStyle: FontStyle.italic,
                    ),
                  )
                else if (message.body.isNotEmpty)
                  SelectableText(
                    message.body,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: textColor,
                    ),
                  ),
                if (message.reaction.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 4),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: scheme.surface,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Text(
                      message.reaction,
                      style: const TextStyle(fontSize: 16),
                    ),
                  ),
                ],
                const SizedBox(height: 4),
                Wrap(
                  spacing: 0,
                  runSpacing: 2,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: <Widget>[
                    if (pending) ...<Widget>[
                      Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: scheme.tertiary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'В очереди',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.tertiary,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ] else if (failed) ...<Widget>[
                      Icon(
                        Icons.error_outline_rounded,
                        size: 14,
                        color: scheme.error,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Ошибка отправки',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.error,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ] else if (outgoing && status == 'read') ...<Widget>[
                      Icon(
                        Icons.done_all_rounded,
                        size: 14,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Прочитано',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: scheme.primary,
                        ),
                      ),
                      const SizedBox(width: 6),
                    ] else if (outgoing && status == 'sent') ...<Widget>[
                      Icon(
                        Icons.done_rounded,
                        size: 14,
                        color: textColor.withValues(alpha: 0.7),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Доставлено',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: textColor.withValues(alpha: 0.7),
                        ),
                      ),
                      const SizedBox(width: 6),
                    ],
                    if (widget.isPinned) ...<Widget>[
                      Icon(
                        Icons.push_pin_rounded,
                        size: 13,
                        color: scheme.primary,
                      ),
                      const SizedBox(width: 3),
                    ],
                    Text(
                      formatDateTime(message.sentAt),
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: textColor.withValues(alpha: 0.7),
                      ),
                    ),
                    if (message.editedAt != null) ...<Widget>[
                      const SizedBox(width: 6),
                      Text(
                        'изменено',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: textColor.withValues(alpha: 0.7),
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ],
                    if ((pending || failed) &&
                        widget.onRetry != null) ...<Widget>[
                      const SizedBox(width: 4),
                      TextButton(
                        onPressed: widget.onRetry,
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          minimumSize: const Size(48, 40),
                          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                        ),
                        child: const Text('Повторить'),
                      ),
                    ],
                    if (widget.onTogglePin != null)
                      IconButton(
                        tooltip: context.tr(
                          widget.isPinned ? 'Открепить' : 'Закрепить',
                        ),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          widget.isPinned
                              ? Icons.push_pin_rounded
                              : Icons.push_pin_outlined,
                          size: 18,
                          color: widget.isPinned
                              ? scheme.primary
                              : textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onTogglePin,
                      ),
                    if (widget.onReply != null)
                      IconButton(
                        tooltip: context.tr('Ответить'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.reply_rounded,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onReply,
                      ),
                    if (widget.onReact != null)
                      IconButton(
                        tooltip: context.tr('Реакция'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.add_reaction_outlined,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onReact,
                      ),
                    if (widget.onForward != null)
                      IconButton(
                        tooltip: context.tr('Переслать'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.forward_rounded,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onForward,
                      ),
                    if (widget.onSaveAttachment != null)
                      IconButton(
                        tooltip: context.tr('Сохранить вложение'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.save_alt_rounded,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onSaveAttachment,
                      ),
                    if (widget.onOpenAttachment != null)
                      IconButton(
                        tooltip: context.tr('Открыть вложение'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.open_in_new_rounded,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onOpenAttachment,
                      ),
                    if (widget.onEdit != null)
                      IconButton(
                        tooltip: context.tr('Редактировать'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.edit_outlined,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onEdit,
                      ),
                    if (widget.onThread != null)
                      IconButton(
                        tooltip: context.tr('Ветка'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.account_tree_outlined,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onThread,
                      ),
                    if (widget.onHistory != null)
                      IconButton(
                        tooltip: context.tr('История сообщения'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.history_rounded,
                          size: 18,
                          color: textColor.withValues(alpha: 0.6),
                        ),
                        onPressed: widget.onHistory,
                      ),
                    if (widget.onDelete != null)
                      IconButton(
                        tooltip: context.tr('Удалить'),
                        padding: const EdgeInsets.all(8),
                        constraints: const BoxConstraints(
                          minWidth: 40,
                          minHeight: 40,
                        ),
                        icon: Icon(
                          Icons.delete_outline_rounded,
                          size: 18,
                          color: textColor.withValues(alpha: 0.55),
                        ),
                        onPressed: widget.onDelete,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Мини-визуализация волны голосового сообщения (Chat 3.0).
class _VoiceWaveformBars extends StatelessWidget {
  const _VoiceWaveformBars({required this.values, required this.color});

  final List<double> values;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final samples = values.length > 28
        ? values.sublist(values.length - 28)
        : values;
    final bars = <Widget>[];
    final step = samples.length <= 1 ? 1 : (samples.length / 28).ceil();
    for (var i = 0; i < samples.length; i += step) {
      final value = samples[i].clamp(0.08, 1.0).toDouble();
      bars.add(
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 0.5),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: FractionallySizedBox(
                heightFactor: value,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(1),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }
    return ExcludeSemantics(
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: bars),
    );
  }
}

class _EditMessageDialog extends StatefulWidget {
  const _EditMessageDialog({required this.initialText});

  final String initialText;

  @override
  State<_EditMessageDialog> createState() => _EditMessageDialogState();
}

class _EditMessageDialogState extends State<_EditMessageDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.edit_outlined),
      title: const Text('Редактировать сообщение'),
      content: SizedBox(
        width: 420,
        child: TextField(
          controller: _controller,
          autofocus: true,
          minLines: 1,
          maxLines: 4,
          decoration: InputDecoration(
            labelText: context.tr('Текст сообщения'),
            prefixIcon: const Icon(Icons.edit_outlined),
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Сохранить'),
        ),
      ],
    );
  }
}

enum _GroupManageAction { saved, left }

/// Компактная центрированная плашка системного сообщения группы (например,
/// «Группа переименована…»): без пузыря, кнопок и статусов доставки.
class _SystemMessageTile extends StatelessWidget {
  const _SystemMessageTile({required this.message});

  final ChatMessageRow message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Container(
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: scheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Icon(
                  Icons.info_outline_rounded,
                  size: 14,
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  message.body,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                    height: 1.3,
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

class _GroupMemberOption {
  const _GroupMemberOption({
    required this.deviceId,
    required this.name,
    required this.platform,
  });

  final String deviceId;
  final String name;
  final String platform;

  String get shortId =>
      deviceId.length > 10 ? '${deviceId.substring(0, 10)}…' : deviceId;
}

/// Диалог управления группой: переименование, изменение состава участников
/// и выход из группы.
class _GroupManageDialog extends ConsumerStatefulWidget {
  const _GroupManageDialog({required this.group});

  final ChatGroup group;

  @override
  ConsumerState<_GroupManageDialog> createState() => _GroupManageDialogState();
}

class _GroupManageDialogState extends ConsumerState<_GroupManageDialog> {
  late final TextEditingController _nameController;
  late final Set<String> _selectedIds;
  bool _saving = false;
  bool _leaving = false;
  String? _error;

  bool get _busy => _saving || _leaving;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.group.name);
    _selectedIds = <String>{...widget.group.memberIds};
  }

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  /// Сопряжённые устройства (с вычисленным deviceId) плюс участники группы,
  /// которых нет в локальном списке сопряжённых, — чтобы не потерять их при
  /// сохранении.
  List<_GroupMemberOption> _buildOptions(List<PairedDevice> devices) {
    final options = <_GroupMemberOption>[];
    final seen = <String>{};
    for (final device in devices) {
      try {
        final peer = pairedPeerFromRow(device);
        if (seen.add(peer.deviceId)) {
          options.add(
            _GroupMemberOption(
              deviceId: peer.deviceId,
              name: device.name,
              platform: device.platform,
            ),
          );
        }
      } catch (_) {
        // Повреждённая запись сопряжённого устройства пропускается.
      }
    }
    for (final memberId in widget.group.memberIds) {
      if (seen.add(memberId)) {
        final storedName = widget.group.memberNames[memberId]?.trim() ?? '';
        options.add(
          _GroupMemberOption(
            deviceId: memberId,
            name: storedName.isEmpty ? memberId : storedName,
            platform: 'Участник группы',
          ),
        );
      }
    }
    return options;
  }

  Map<String, String> _pairedMemberNames(List<PairedDevice> devices) {
    final names = <String, String>{};
    for (final device in devices) {
      try {
        names[pairedPeerFromRow(device).deviceId] = device.name;
      } catch (_) {
        // Повреждённая запись игнорируется.
      }
    }
    return names;
  }

  Future<void> _save() async {
    if (_busy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    final devices =
        ref.read(pairedDevicesProvider).asData?.value ?? const <PairedDevice>[];
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await services.chat.updateGroup(
        widget.group.id,
        name: _nameController.text,
        memberIds: _selectedIds.toList(growable: false),
        memberNames: _pairedMemberNames(devices),
      );
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(_GroupManageAction.saved);
    } on ChatException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = error.message;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _error = 'Не удалось сохранить группу: $error';
      });
    }
  }

  Future<void> _leave() async {
    if (_busy) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.logout_rounded),
        title: const Text('Покинуть группу?'),
        content: const Text(
          'Группа и её сообщения на этом устройстве будут удалены. У других участников переписка сохранится.',
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
              foregroundColor: Theme.of(dialogContext).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Покинуть'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final services = ref.read(appServicesProvider);
    setState(() {
      _leaving = true;
      _error = null;
    });
    try {
      await services.chat.leaveGroup(widget.group.id);
      if (!mounted) {
        return;
      }
      Navigator.of(context).pop(_GroupManageAction.left);
    } on ChatException catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _leaving = false;
        _error = error.message;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _leaving = false;
        _error = 'Не удалось покинуть группу: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final devicesAsync = ref.watch(pairedDevicesProvider);
    final devices = devicesAsync.asData?.value ?? const <PairedDevice>[];
    final loadingDevices = devicesAsync.isLoading && !devicesAsync.hasValue;
    final devicesError = devicesAsync.hasError && !devicesAsync.hasValue;
    final options = loadingDevices
        ? const <_GroupMemberOption>[]
        : _buildOptions(devices);
    final maxWidth = (MediaQuery.sizeOf(context).width - 112)
        .clamp(240.0, 440.0)
        .toDouble();
    final maxListHeight = (MediaQuery.sizeOf(context).height * 0.32)
        .clamp(120.0, 240.0)
        .toDouble();
    final busy = _busy;
    return AlertDialog(
      icon: const Icon(Icons.manage_accounts_outlined),
      title: const Text('Управление группой'),
      content: SizedBox(
        width: maxWidth,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              TextField(
                controller: _nameController,
                enabled: !busy,
                maxLength: LanChatService.maxGroupNameLength,
                textInputAction: TextInputAction.done,
                decoration: InputDecoration(
                  labelText: context.tr('Название группы'),
                  prefixIcon: const Icon(Icons.group_rounded),
                ),
              ),
              const SizedBox(height: 2),
              Text(
                'Участники (сопряжённые устройства):',
                style: theme.textTheme.labelLarge,
              ),
              const SizedBox(height: 4),
              if (loadingDevices)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 16),
                  child: Center(child: CircularProgressIndicator()),
                )
              else ...<Widget>[
                if (devicesError)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'Не удалось загрузить устройства: ${devicesAsync.error}',
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.error,
                          ),
                        ),
                        const SizedBox(height: 6),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : () => ref.invalidate(pairedDevicesProvider),
                          icon: const Icon(Icons.refresh_rounded, size: 18),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                if (options.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Сопряжённых устройств пока нет. Сначала сопрягите устройство.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  )
                else
                  ConstrainedBox(
                    constraints: BoxConstraints(maxHeight: maxListHeight),
                    child: ListView.builder(
                      shrinkWrap: true,
                      primary: false,
                      itemCount: options.length,
                      itemBuilder: (context, index) {
                        final option = options[index];
                        return CheckboxListTile(
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _selectedIds.contains(option.deviceId),
                          title: Text(
                            option.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${option.platform} · ${option.shortId}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          onChanged: busy
                              ? null
                              : (value) {
                                  setState(() {
                                    if (value == true) {
                                      _selectedIds.add(option.deviceId);
                                    } else {
                                      _selectedIds.remove(option.deviceId);
                                    }
                                    _error = null;
                                  });
                                },
                        );
                      },
                    ),
                  ),
              ],
              if (_selectedIds.isEmpty) ...<Widget>[
                const SizedBox(height: 6),
                Text(
                  'Выберите хотя бы одного участника группы.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 8,
                  ),
                  decoration: BoxDecoration(
                    color: scheme.errorContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Icon(
                        Icons.error_outline_rounded,
                        size: 18,
                        color: scheme.onErrorContainer,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _error!,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: scheme.onErrorContainer,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  onPressed: busy ? null : _leave,
                  style: TextButton.styleFrom(foregroundColor: scheme.error),
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('Покинуть группу'),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: busy ? null : _save,
          child: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Сохранить'),
        ),
      ],
    );
  }
}

class _SearchResultTile extends StatelessWidget {
  const _SearchResultTile({
    required this.message,
    required this.query,
    required this.onTap,
  });

  final ChatMessageRow message;
  final String query;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final sender = message.outgoing
        ? 'Вы'
        : (message.senderName.trim().isEmpty
              ? 'Собеседник'
              : message.senderName.trim());
    final hasAttachment = message.attachmentName.isNotEmpty;
    final preview = _chatMessagePreview(message);
    final hasBody = message.body.trim().isNotEmpty;
    final normalizedQuery = query.trim().toLowerCase();
    final matchesQuery =
        normalizedQuery.isNotEmpty &&
        '${message.body}\n${message.attachmentName}\n${message.senderName}'
            .toLowerCase()
            .contains(normalizedQuery);
    return Semantics(
      button: true,
      label: '$sender: $preview',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              CircleAvatar(
                radius: 16,
                backgroundColor: message.outgoing
                    ? scheme.primaryContainer
                    : scheme.surfaceContainerHighest,
                child: Icon(
                  message.outgoing
                      ? Icons.person_rounded
                      : Icons.person_outline_rounded,
                  size: 18,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            sender,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        if (message.isPinned) ...<Widget>[
                          Icon(
                            Icons.push_pin_rounded,
                            size: 14,
                            color: scheme.primary,
                          ),
                          const SizedBox(width: 4),
                        ],
                        if (message.kind == 'voice')
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.mic_rounded,
                              size: 14,
                              color: scheme.onSurfaceVariant,
                            ),
                          )
                        else if (hasAttachment)
                          Padding(
                            padding: const EdgeInsets.only(right: 4),
                            child: Icon(
                              Icons.attach_file_rounded,
                              size: 14,
                              color: scheme.onSurfaceVariant,
                            ),
                          ),
                        Text(
                          formatDateTime(message.sentAt),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: scheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Container(
                      padding: matchesQuery
                          ? const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            )
                          : EdgeInsets.zero,
                      decoration: matchesQuery
                          ? BoxDecoration(
                              color: scheme.tertiaryContainer.withValues(
                                alpha: 0.45,
                              ),
                              borderRadius: BorderRadius.circular(4),
                            )
                          : null,
                      child: Text(
                        preview,
                        maxLines: 3,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          fontWeight: matchesQuery
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                    if (hasAttachment && hasBody) ...<Widget>[
                      const SizedBox(height: 2),
                      Row(
                        children: <Widget>[
                          Icon(
                            message.kind == 'voice'
                                ? Icons.mic_rounded
                                : Icons.attach_file_rounded,
                            size: 13,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Expanded(
                            child: Text(
                              message.attachmentName,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: matchesQuery
                                    ? scheme.primary
                                    : scheme.onSurfaceVariant,
                                fontWeight: matchesQuery
                                    ? FontWeight.w700
                                    : FontWeight.normal,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AttachmentsGalleryDialog extends ConsumerStatefulWidget {
  const _AttachmentsGalleryDialog({
    required this.groupId,
    required this.personalOnly,
    required this.onOpen,
    required this.onSave,
  });

  final String? groupId;
  final bool personalOnly;
  final ValueChanged<ChatMessageRow> onOpen;
  final ValueChanged<ChatMessageRow> onSave;

  @override
  ConsumerState<_AttachmentsGalleryDialog> createState() =>
      _AttachmentsGalleryDialogState();
}

class _AttachmentsGalleryDialogState
    extends ConsumerState<_AttachmentsGalleryDialog> {
  static const int _pageSize = 50;
  static const List<(String, String)> _filters = <(String, String)>[
    ('', 'Все'),
    ('image', 'Изображения'),
    ('video', 'Видео'),
    ('file', 'Файлы'),
    ('voice', 'Голосовые'),
  ];

  String _filter = '';
  List<ChatMessageRow> _items = const <ChatMessageRow>[];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = false;
  int _total = 0;
  ChatMessageCursor? _cursor;
  String? _error;
  int _token = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_load(reset: true));
  }

  Future<void> _load({required bool reset}) async {
    if (!reset && (_cursor == null || !_hasMore || _loadingMore)) {
      return;
    }
    final token = reset ? ++_token : _token;
    final before = reset ? null : _cursor;
    setState(() {
      if (reset) {
        _loading = true;
        _error = null;
      } else {
        _loadingMore = true;
      }
    });
    try {
      final result = await ref
          .read(appServicesProvider)
          .chat
          .loadAttachments(
            groupId: widget.groupId,
            personalOnly: widget.personalOnly,
            kind: _filter,
            limit: _pageSize,
            before: before,
          );
      if (!mounted || token != _token) {
        return;
      }
      setState(() {
        if (reset) {
          _items = List<ChatMessageRow>.of(result.messages);
        } else {
          final existing = <String, ChatMessageRow>{
            for (final item in _items) item.id: item,
          };
          _items = <ChatMessageRow>[
            ..._items,
            ...result.messages.where(
              (message) => !existing.containsKey(message.id),
            ),
          ];
        }
        _hasMore = result.hasMore;
        _cursor = result.nextCursor;
        _total = result.totalCount;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted || token != _token) {
        return;
      }
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (reset) {
          _error = '$error';
        }
      });
    }
  }

  Future<void> _selectFilter(String filter) async {
    if (_filter == filter) {
      return;
    }
    _token++;
    setState(() {
      _filter = filter;
      _items = const <ChatMessageRow>[];
      _cursor = null;
      _hasMore = false;
      _total = 0;
      _error = null;
    });
    await _load(reset: true);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final maxWidth = (MediaQuery.sizeOf(context).width - 40)
        .clamp(240.0, 760.0)
        .toDouble();
    final maxHeight = (MediaQuery.sizeOf(context).height * 0.62)
        .clamp(240.0, 640.0)
        .toDouble();
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      icon: const Icon(Icons.photo_library_outlined),
      title: const Text('Галерея вложений'),
      contentPadding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      content: SizedBox(
        width: maxWidth,
        height: maxHeight,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Wrap(
              spacing: 6,
              runSpacing: 4,
              children: <Widget>[
                for (final entry in _filters)
                  ChoiceChip(
                    label: Text(entry.$2),
                    selected: _filter == entry.$1,
                    visualDensity: VisualDensity.compact,
                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    onSelected: (_) => unawaited(_selectFilter(entry.$1)),
                  ),
              ],
            ),
            const SizedBox(height: 6),
            Expanded(child: _buildBody(context)),
            if (!_loading && _error == null && _items.isNotEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  runSpacing: 4,
                  children: <Widget>[
                    Text(
                      'Показано ${_items.length} из $_total',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    if (_loadingMore)
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    else if (_hasMore)
                      TextButton(
                        onPressed: () => unawaited(_load(reset: false)),
                        style: TextButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                          minimumSize: const Size(48, 36),
                        ),
                        child: const Text('Показать ещё'),
                      ),
                  ],
                ),
              ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _buildBody(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.error_outline_rounded, size: 40, color: scheme.error),
              const SizedBox(height: 8),
              Text(
                'Не удалось загрузить вложения: $_error',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              FilledButton.tonalIcon(
                onPressed: () => unawaited(_load(reset: true)),
                icon: const Icon(Icons.refresh_rounded, size: 18),
                label: const Text('Повторить'),
              ),
            ],
          ),
        ),
      );
    }
    if (_items.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(
                Icons.perm_media_outlined,
                size: 48,
                color: scheme.onSurfaceVariant,
              ),
              const SizedBox(height: 10),
              Text(
                _filter.isEmpty
                    ? 'Вложений пока нет.'
                    : 'Вложений по выбранному фильтру нет.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium,
              ),
              const SizedBox(height: 4),
              Text(
                'Отправленные и полученные файлы, изображения, видео и голосовые появятся здесь.',
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final columns = width >= 600 ? 3 : (width >= 340 ? 2 : 1);
        final extent = columns == 1 ? 140.0 : 200.0;
        return GridView.builder(
          padding: const EdgeInsets.only(top: 4, bottom: 4),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: columns,
            crossAxisSpacing: 8,
            mainAxisSpacing: 8,
            mainAxisExtent: extent,
          ),
          itemCount: _items.length,
          itemBuilder: (context, index) {
            final message = _items[index];
            return _AttachmentGalleryTile(
              key: ValueKey<String>('gallery-${message.id}'),
              message: message,
              onOpen: () => widget.onOpen(message),
              onSave: () => widget.onSave(message),
              onJump: () => Navigator.of(context).pop(message),
            );
          },
        );
      },
    );
  }
}

class _AttachmentGalleryTile extends StatefulWidget {
  const _AttachmentGalleryTile({
    super.key,
    required this.message,
    required this.onOpen,
    required this.onSave,
    required this.onJump,
  });

  final ChatMessageRow message;
  final VoidCallback onOpen;
  final VoidCallback onSave;
  final VoidCallback onJump;

  @override
  State<_AttachmentGalleryTile> createState() => _AttachmentGalleryTileState();
}

class _AttachmentGalleryTileState extends State<_AttachmentGalleryTile> {
  bool _localImageExists = false;
  String _checkedPath = '';

  @override
  void initState() {
    super.initState();
    unawaited(_refreshAvailability());
  }

  @override
  void didUpdateWidget(covariant _AttachmentGalleryTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.attachmentPath != widget.message.attachmentPath) {
      unawaited(_refreshAvailability());
    }
  }

  Future<void> _refreshAvailability() async {
    final path = widget.message.attachmentPath.trim();
    if (_checkedPath == path) {
      return;
    }
    _checkedPath = path;
    var exists = false;
    if (path.isNotEmpty) {
      try {
        exists = await File(path).exists();
      } catch (_) {
        exists = false;
      }
    }
    if (!mounted || exists == _localImageExists) {
      return;
    }
    setState(() => _localImageExists = exists);
  }

  static const List<String> _imageExtensions = <String>[
    '.jpg',
    '.jpeg',
    '.png',
    '.gif',
    '.webp',
    '.bmp',
    '.heic',
    '.heif',
  ];

  static const List<String> _videoExtensions = <String>[
    '.mp4',
    '.mov',
    '.mkv',
    '.avi',
    '.webm',
    '.m4v',
    '.3gp',
    '.wmv',
  ];

  bool _hasExtension(String name, List<String> extensions) {
    final lower = name.toLowerCase();
    return extensions.any(lower.endsWith);
  }

  bool get _isVoice =>
      widget.message.kind == 'voice' ||
      _hasExtension(widget.message.attachmentName, const <String>[
        '.mp3',
        '.m4a',
        '.aac',
        '.wav',
        '.ogg',
        '.opus',
        '.flac',
      ]);

  bool get _isImage =>
      _hasExtension(widget.message.attachmentName, _imageExtensions);

  bool get _isVideo =>
      _hasExtension(widget.message.attachmentName, _videoExtensions);

  IconData get _icon {
    if (_isVoice) {
      return Icons.mic_rounded;
    }
    if (_isVideo) {
      return Icons.videocam_rounded;
    }
    if (_isImage) {
      return Icons.image_outlined;
    }
    return Icons.insert_drive_file_outlined;
  }

  Widget _buildPreview(ThemeData theme) {
    final scheme = theme.colorScheme;
    final path = widget.message.attachmentPath.trim();
    final showImage =
        _isImage && !_isVoice && path.isNotEmpty && _localImageExists;
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Container(
        color: scheme.surfaceContainerHighest,
        alignment: Alignment.center,
        child: showImage
            ? Image.file(
                File(path),
                fit: BoxFit.cover,
                width: double.infinity,
                height: double.infinity,
                errorBuilder: (context, error, stackTrace) =>
                    Icon(_icon, size: 36, color: scheme.onSurfaceVariant),
              )
            : Icon(_icon, size: 36, color: scheme.onSurfaceVariant),
      ),
    );
  }

  Widget _buildInfo(BuildContext context, {required bool compact}) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final message = widget.message;
    final sender = message.outgoing
        ? 'Вы'
        : (message.senderName.trim().isEmpty
              ? 'Собеседник'
              : message.senderName.trim());
    final title = _isVoice ? 'Голосовое сообщение' : message.attachmentName;
    final sizeLine = _isVoice
        ? '${(message.voiceDurationMs / 1000).round()} с · ${formatBytes(message.attachmentSize)}'
        : formatBytes(message.attachmentSize);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Text(
          title,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.bodySmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '$sender · $sizeLine',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        Text(
          formatDateTime(message.sentAt),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Row(
          mainAxisAlignment: compact
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          children: <Widget>[
            IconButton(
              tooltip: context.tr('Открыть'),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              icon: const Icon(Icons.open_in_new_rounded, size: 18),
              onPressed: widget.onOpen,
            ),
            IconButton(
              tooltip: context.tr('Сохранить'),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              icon: const Icon(Icons.save_alt_rounded, size: 18),
              onPressed: widget.onSave,
            ),
            IconButton(
              tooltip: context.tr('Перейти к сообщению'),
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.all(6),
              constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
              icon: const Icon(Icons.chat_bubble_outline_rounded, size: 18),
              onPressed: widget.onJump,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: theme.colorScheme.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide = constraints.maxWidth >= 220;
            if (wide) {
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(width: 84, height: 84, child: _buildPreview(theme)),
                  const SizedBox(width: 10),
                  Expanded(child: _buildInfo(context, compact: false)),
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Expanded(child: _buildPreview(theme)),
                const SizedBox(height: 6),
                _buildInfo(context, compact: true),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _ChatExportPassphraseDialog extends StatefulWidget {
  const _ChatExportPassphraseDialog();

  @override
  State<_ChatExportPassphraseDialog> createState() =>
      _ChatExportPassphraseDialogState();
}

class _ChatExportPassphraseDialogState
    extends State<_ChatExportPassphraseDialog> {
  final TextEditingController _passphraseController = TextEditingController();
  final TextEditingController _confirmController = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _passphraseController.dispose();
    _confirmController.dispose();
    super.dispose();
  }

  void _submit() {
    final phrase = _passphraseController.text.trim();
    if (phrase.length < ChatExportService.minPassphraseLength) {
      setState(
        () => _error = 'Парольная фраза должна быть не короче 8 символов',
      );
      return;
    }
    if (_confirmController.text.trim() != phrase) {
      setState(() => _error = 'Парольные фразы не совпадают');
      return;
    }
    Navigator.of(context).pop(phrase);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final maxWidth = (MediaQuery.sizeOf(context).width - 80)
        .clamp(220.0, 460.0)
        .toDouble();
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      icon: const Icon(Icons.lock_outline_rounded),
      title: const Text('Зашифрованный экспорт переписки'),
      content: SizedBox(
        width: maxWidth,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Парольная фраза шифрует переписку (PBKDF2-HMAC-SHA256 + AES-256-GCM). Без неё восстановить переписку невозможно — сохраните её отдельно. Фраза не сохраняется.',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _passphraseController,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                autofocus: true,
                onChanged: (_) {
                  if (_error != null) {
                    setState(() => _error = null);
                  }
                },
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: context.tr('Парольная фраза'),
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _confirmController,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: context.tr('Повторите парольную фразу'),
                  prefixIcon: const Icon(Icons.lock_outline_rounded),
                ),
              ),
              if (_error != null) ...<Widget>[
                const SizedBox(height: 8),
                Text(
                  _error!,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(onPressed: _submit, child: const Text('Продолжить')),
      ],
    );
  }
}
