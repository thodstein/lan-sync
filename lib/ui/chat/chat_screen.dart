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
import '../../sync/chat/lan_chat_service.dart';
import '../../sync/chat/voice_call_service.dart';
import '../l10n_ui.dart';
import 'call_screen.dart';
import '../providers.dart';
import '../ui_formatters.dart';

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

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final services = ref.read(appServicesProvider);
      unawaited(services.db.setKv(KvKeys.chatUnread, '0'));
      unawaited(services.chat.flushPendingMessages());
      unawaited(services.chat.markIncomingRead());
      unawaited(_loadMeta());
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
        if (!mounted || message.groupId.isEmpty) {
          return;
        }
        if (!_groups.any((group) => group.id == message.groupId)) {
          unawaited(_loadMeta());
        }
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

  Future<void> _loadMeta() async {
    final services = ref.read(appServicesProvider);
    final groups = await services.chat.loadGroups();
    final local = await services.chat.getLocalPresence();
    if (!mounted) {
      return;
    }
    setState(() {
      _groups = groups;
      _localPresence = local;
      if (_selectedGroupId.isNotEmpty &&
          !groups.any((group) => group.id == _selectedGroupId)) {
        _selectedGroupId = '';
      }
    });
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

  String _previewOf(ChatMessageRow message) {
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
      await ref.read(appServicesProvider).chat.deleteMessage(message.id);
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
      final message = await services.chat.sendAttachment(
        path,
        caption: caption,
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
      _snack('История чата очищена.');
    } catch (error) {
      _snack('Не удалось очистить историю: $error');
    }
  }

  Future<void> _exportChat() async {
    final services = ref.read(appServicesProvider);
    final selectedGroupId = _selectedGroupId;
    final cached = ref.read(chatMessagesProvider).asData?.value;
    final allMessages = cached ?? await services.db.getChatMessages();
    final groups = _groups.isNotEmpty
        ? _groups
        : await services.chat.loadGroups();
    if (!mounted) {
      return;
    }
    final conversationMessages = allMessages
        .where(
          (message) => selectedGroupId.isEmpty
              ? message.groupId.isEmpty
              : message.groupId == selectedGroupId,
        )
        .toList(growable: false);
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
        final maxWidth = (MediaQuery.sizeOf(dialogContext).width - 112)
            .clamp(260.0, 560.0)
            .toDouble();
        return AlertDialog(
          icon: const Icon(Icons.ios_share_rounded),
          title: const Text('Экспорт переписки'),
          content: SizedBox(
            width: maxWidth,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: SingleChildScrollView(child: SelectableText(transcript)),
            ),
          ),
          actions: <Widget>[
            TextButton.icon(
              onPressed: () async {
                try {
                  await Clipboard.setData(ClipboardData(text: transcript));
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
              label: const Text('Копировать'),
            ),
            FilledButton.icon(
              onPressed: () async {
                try {
                  final stamp = DateTime.now()
                      .toIso8601String()
                      .replaceAll(':', '-')
                      .replaceAll('.', '-')
                      .substring(0, 19);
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
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Закрыть'),
            ),
          ],
        );
      },
    );
  }

  String _formatVoiceDuration(int millis) {
    final totalSeconds = (millis / 1000).round();
    final minutes = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final seconds = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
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
    });
    final messagesAsync = ref.watch(chatMessagesProvider);
    final allMessages = messagesAsync.asData?.value ?? const <ChatMessageRow>[];
    final selectedGroup = _selectedGroupId.isEmpty
        ? null
        : _groups.where((group) => group.id == _selectedGroupId).firstOrNull;
    final conversationMessages = allMessages
        .where(
          (message) => _selectedGroupId.isEmpty
              ? message.groupId.isEmpty
              : message.groupId == _selectedGroupId,
        )
        .toList(growable: false);
    final normalizedQuery = _searchQuery.trim().toLowerCase();
    final visibleMessages = normalizedQuery.isEmpty
        ? conversationMessages
        : conversationMessages
              .where(
                (message) =>
                    message.body.toLowerCase().contains(normalizedQuery) ||
                    message.attachmentName.toLowerCase().contains(
                      normalizedQuery,
                    ) ||
                    message.senderName.toLowerCase().contains(normalizedQuery),
              )
              .toList(growable: false);
    final reversed = visibleMessages.reversed.toList(growable: false);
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

    final headerActions = <Widget>[
      if (selectedGroup == null)
        headerAction(Icons.call_rounded, 'Позвонить', _startVoiceCall),
      headerAction(
        Icons.phone_in_talk_outlined,
        'Журнал звонков',
        _showCallHistory,
      ),
      headerAction(
        Icons.notifications_active_outlined,
        'История уведомлений',
        _showNotificationHistory,
      ),
      headerAction(Icons.ios_share_rounded, 'Экспорт переписки', _exportChat),
      headerAction(
        Icons.delete_sweep_outlined,
        'Очистить',
        conversationMessages.isEmpty ? null : _clearHistory,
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
                              const DropdownMenuItem<String>(
                                value: '',
                                child: Text(
                                  'Личный чат',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                              for (final group in _groups)
                                DropdownMenuItem<String>(
                                  value: group.id,
                                  child: Text(
                                    'Группа: ${group.name}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                            ],
                            onChanged: (value) {
                              setState(() {
                                _selectedGroupId = value ?? '';
                                _replyTo = null;
                              });
                            },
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
            onChanged: (value) => setState(() => _searchQuery = value),
            decoration: InputDecoration(
              labelText: context.tr('Поиск по сообщениям и вложениям'),
              prefixIcon: const Icon(Icons.search_rounded),
              suffixIcon: _searchQuery.isEmpty
                  ? null
                  : IconButton(
                      tooltip: context.tr('Очистить'),
                      icon: const Icon(Icons.clear_rounded),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _searchQuery = '');
                      },
                    ),
            ),
          ),
        ),
        Expanded(
          child: messagesAsync.hasError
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
                          'Ошибка загрузки чата: ${messagesAsync.error}',
                          textAlign: TextAlign.center,
                          style: theme.textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 12),
                        FilledButton.tonalIcon(
                          onPressed: () => ref.invalidate(chatMessagesProvider),
                          icon: const Icon(Icons.refresh_rounded),
                          label: const Text('Повторить'),
                        ),
                      ],
                    ),
                  ),
                )
              : messagesAsync.isLoading && !messagesAsync.hasValue
              ? const Center(child: CircularProgressIndicator())
              : visibleMessages.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(
                          conversationMessages.isEmpty
                              ? Icons.forum_outlined
                              : Icons.search_off_rounded,
                          size: 52,
                          color: scheme.onSurfaceVariant,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          conversationMessages.isEmpty
                              ? 'Пока нет сообщений. Напишите первое сообщение — оно придёт по E2EE-каналу.'
                              : 'Сообщений по запросу «$_searchQuery» не найдено.',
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
                      message: message,
                      showSenderName:
                          selectedGroup != null && !message.outgoing,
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
                              message.kind == 'text' &&
                              message.attachmentName.isEmpty &&
                              message.body.isNotEmpty
                          ? () => unawaited(_editMessage(message))
                          : null,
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
    required this.message,
    this.onRetry,
    this.onDelete,
    this.onReply,
    this.onReact,
    this.onForward,
    this.onSaveAttachment,
    this.onOpenAttachment,
    this.onEdit,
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
                if (message.replyPreview.isNotEmpty)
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
                if (message.attachmentName.isNotEmpty) ...<Widget>[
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
                                hasLocalImage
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
                if (message.body.isNotEmpty)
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
