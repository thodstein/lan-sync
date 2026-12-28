/// Диалоги Chat 3.0: ветка/ответы сообщения, история версий и управление
/// шифрованными групповыми ключами.
///
/// Использует только существующие строки словаря (переводы централизованы в
/// `lib/l10n/`), поэтому не требует новых ключей локализации.
library;

import 'dart:async';

import '../../core/database/app_database.dart';
import '../../sync/chat/group_key_service.dart';
import '../../sync/chat/lan_chat_service.dart';
import '../l10n_ui.dart';

/// Диалог ветки: список ответов корневого сообщения и переход к истории
/// каждого ответа. Поддерживает догрузку более старых ответов.
class ChatThreadDialog extends StatefulWidget {
  const ChatThreadDialog({
    required this.chat,
    required this.rootId,
    this.rootPreview = '',
    super.key,
  });

  final LanChatService chat;
  final String rootId;
  final String rootPreview;

  @override
  State<ChatThreadDialog> createState() => _ChatThreadDialogState();
}

class _ChatThreadDialogState extends State<ChatThreadDialog> {
  bool _loading = true;
  String? _error;
  bool _loadingMore = false;
  List<ChatMessageRow> _messages = const <ChatMessageRow>[];
  ChatMessageCursor? _nextCursor;
  bool _hasMore = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final page = await widget.chat.loadThreadMessages(widget.rootId);
      if (!mounted) {
        return;
      }
      setState(() {
        _messages = page.messages;
        _hasMore = page.hasMore;
        _nextCursor = page.nextCursor;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _loadMore() async {
    final cursor = _nextCursor;
    if (_loadingMore || !_hasMore || cursor == null) {
      return;
    }
    setState(() {
      _loadingMore = true;
    });
    try {
      final page = await widget.chat.loadThreadMessages(
        widget.rootId,
        before: cursor,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _messages = <ChatMessageRow>[...page.messages, ..._messages];
        _hasMore = page.hasMore;
        _nextCursor = page.nextCursor;
        _loadingMore = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loadingMore = false;
        _error = '$error';
      });
    }
  }

  Future<void> _openHistory(ChatMessageRow message) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => ChatMessageHistoryDialog(
        chat: widget.chat,
        messageId: message.id,
        messagePreview: message.deletedAt != null
            ? LanChatService.deletedMessagePlaceholder
            : message.body,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = (media.width - 112).clamp(280.0, 560.0).toDouble();
    final maxHeight = (media.height * 0.65).clamp(220.0, 520.0).toDouble();
    return AlertDialog(
      icon: const Icon(Icons.forum_outlined),
      title: Text(
        widget.rootPreview.trim().isEmpty ? 'Чат' : widget.rootPreview,
      ),
      content: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: _buildContent(context),
        ),
      ),
      actions: <Widget>[
        if (_hasMore && _error == null && !_loading)
          TextButton.icon(
            onPressed: _loadingMore ? null : _loadMore,
            icon: const Icon(Icons.expand_more_rounded, size: 18),
            label: const Text('Загрузка…'),
          ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context) {
    if (_loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Загрузка…'),
            ],
          ),
        ),
      );
    }
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline_rounded, size: 36),
            const SizedBox(height: 8),
            const Text('Ошибка'),
            const SizedBox(height: 4),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    if (_messages.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: Text('Нет записей')),
      );
    }
    return ListView.builder(
      shrinkWrap: true,
      itemCount: _messages.length,
      itemBuilder: (context, index) {
        final message = _messages[index];
        final deleted = message.deletedAt != null;
        final body = deleted
            ? LanChatService.deletedMessagePlaceholder
            : message.body;
        return ListTile(
          dense: true,
          leading: Icon(
            deleted ? Icons.delete_outline_rounded : Icons.chat_bubble_outline,
            size: 20,
          ),
          title: Text(
            message.senderName.trim().isEmpty
                ? (message.outgoing ? 'PC' : 'LAN')
                : message.senderName,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Text(
            body.isEmpty
                ? (message.attachmentName.isNotEmpty
                      ? message.attachmentName
                      : '#${message.kind}')
                : body,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
          trailing: IconButton(
            icon: const Icon(Icons.history_rounded, size: 20),
            onPressed: () => _openHistory(message),
          ),
          onTap: () => _openHistory(message),
        );
      },
    );
  }
}

/// Диалог истории редактирования/удаления сообщения с возможностью
/// восстановить предыдущую версию (для исходящих текстовых сообщений).
class ChatMessageHistoryDialog extends StatefulWidget {
  const ChatMessageHistoryDialog({
    required this.chat,
    required this.messageId,
    this.messagePreview = '',
    super.key,
  });

  final LanChatService chat;
  final String messageId;
  final String messagePreview;

  @override
  State<ChatMessageHistoryDialog> createState() =>
      _ChatMessageHistoryDialogState();
}

class _ChatMessageHistoryDialogState extends State<ChatMessageHistoryDialog> {
  bool _loading = true;
  bool _working = false;
  String? _error;
  List<ChatMessageHistoryRow> _entries = const <ChatMessageHistoryRow>[];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final entries = await widget.chat.loadMessageHistory(widget.messageId);
      if (!mounted) {
        return;
      }
      setState(() {
        _entries = entries;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _restore(ChatMessageHistoryRow entry) async {
    if (_working) {
      return;
    }
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      await widget.chat.revertMessageEdit(
        widget.messageId,
        historyId: entry.id,
      );
      if (!mounted) {
        return;
      }
      await _load();
      if (mounted) {
        setState(() {
          _working = false;
        });
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _working = false;
        _error = '$error';
      });
    }
  }

  String _formatTime(DateTime value) {
    final local = value.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.day)}.${two(local.month)}.${local.year} '
        '${two(local.hour)}:${two(local.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = (media.width - 112).clamp(280.0, 560.0).toDouble();
    final maxHeight = (media.height * 0.6).clamp(200.0, 460.0).toDouble();
    return AlertDialog(
      icon: const Icon(Icons.history_rounded),
      title: Text(
        widget.messagePreview.trim().isEmpty ? 'Чат' : widget.messagePreview,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
      ),
      content: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: _buildContent(context),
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

  Widget _buildContent(BuildContext context) {
    if (_loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Загрузка…'),
            ],
          ),
        ),
      );
    }
    if (_error != null && _entries.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            const Icon(Icons.error_outline_rounded, size: 36),
            const SizedBox(height: 8),
            const Text('Ошибка'),
            const SizedBox(height: 4),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    if (_entries.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: Text('Нет записей')),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      itemCount: _entries.length + (_error == null ? 0 : 1),
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index == 0 && _error != null) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          );
        }
        final entry = _entries[index - (_error == null ? 0 : 1)];
        final canRestore =
            entry.action == 'edit' && entry.previousBody.trim().isNotEmpty;
        return ListTile(
          dense: true,
          leading: Icon(
            entry.action == 'delete'
                ? Icons.delete_outline_rounded
                : entry.action == 'revert'
                ? Icons.undo_rounded
                : Icons.edit_outlined,
            size: 20,
          ),
          title: Text(
            '${entry.action} · ${entry.actorName.trim().isEmpty ? 'LAN' : entry.actorName}',
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(_formatTime(entry.timestamp)),
              if (entry.previousBody.isNotEmpty)
                Text(
                  '− ${entry.previousBody}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              if (entry.newBody.isNotEmpty)
                Text(
                  '+ ${entry.newBody}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
          trailing: canRestore
              ? TextButton(
                  onPressed: _working ? null : () => _restore(entry),
                  child: const Text('Восстановить'),
                )
              : null,
        );
      },
    );
  }
}

/// Диалог управления шифрованными групповыми ключами: просмотр эпох,
/// участников с конвертами, отсутствующих ключей и ротация/создание ключа.
class ChatGroupKeysDialog extends StatefulWidget {
  const ChatGroupKeysDialog({
    required this.service,
    required this.groupId,
    required this.memberIds,
    this.groupName = '',
    this.memberNames = const <String, String>{},
    this.onKeyChanged,
    super.key,
  });

  final GroupKeyService service;
  final String groupId;
  final List<String> memberIds;
  final String groupName;
  final Map<String, String> memberNames;

  /// Вызывается после создания/ротации ключа (например, для рассылки
  /// конвертов участникам группы по RPC).
  final Future<void> Function()? onKeyChanged;

  @override
  State<ChatGroupKeysDialog> createState() => _ChatGroupKeysDialogState();
}

class _ChatGroupKeysDialogState extends State<ChatGroupKeysDialog> {
  bool _loading = true;
  bool _working = false;
  String? _error;
  List<GroupKeyInfo> _epochs = const <GroupKeyInfo>[];

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final epochs = await widget.service.listGroupKeyEpochs(
        widget.groupId,
        memberIds: widget.memberIds,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _epochs = epochs;
        _loading = false;
        _error = null;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _loading = false;
        _error = '$error';
      });
    }
  }

  Future<void> _createOrRotate() async {
    if (_working) {
      return;
    }
    setState(() {
      _working = true;
      _error = null;
    });
    try {
      if (_epochs.isEmpty) {
        await widget.service.ensureGroupKey(widget.groupId, widget.memberIds);
      } else {
        await widget.service.rotateGroupKey(widget.groupId, widget.memberIds);
      }
      try {
        await widget.onKeyChanged?.call();
      } catch (_) {
        // Рассылка конвертов недоступным участникам повторится позже.
      }
      if (!mounted) {
        return;
      }
      final epochs = await widget.service.listGroupKeyEpochs(
        widget.groupId,
        memberIds: widget.memberIds,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _epochs = epochs;
        _working = false;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _working = false;
        _error = '$error';
      });
    }
  }

  String _memberLabel(String deviceId) {
    final name = widget.memberNames[deviceId]?.trim() ?? '';
    if (name.isNotEmpty && name != deviceId) {
      return '$name ($deviceId)';
    }
    return deviceId;
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.sizeOf(context);
    final width = (media.width - 112).clamp(280.0, 560.0).toDouble();
    final maxHeight = (media.height * 0.6).clamp(200.0, 460.0).toDouble();
    return AlertDialog(
      icon: const Icon(Icons.key_rounded),
      title: Text(
        widget.groupName.trim().isEmpty ? 'Группа' : widget.groupName,
      ),
      content: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: _buildContent(context),
        ),
      ),
      actions: <Widget>[
        TextButton.icon(
          onPressed: _working ? null : _createOrRotate,
          icon: const Icon(Icons.autorenew_rounded, size: 18),
          label: const Text('Создать новый ключ'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }

  Widget _buildContent(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_loading) {
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              CircularProgressIndicator(),
              SizedBox(height: 12),
              Text('Загрузка…'),
            ],
          ),
        ),
      );
    }
    if (_error != null && _epochs.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.error_outline_rounded, size: 36, color: scheme.error),
            const SizedBox(height: 8),
            const Text('Ошибка'),
            const SizedBox(height: 4),
            Text(_error!, textAlign: TextAlign.center),
            const SizedBox(height: 12),
            FilledButton.tonalIcon(
              onPressed: _load,
              icon: const Icon(Icons.refresh_rounded),
              label: const Text('Повторить'),
            ),
          ],
        ),
      );
    }
    if (_epochs.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 24),
        child: Center(child: Text('Нет записей')),
      );
    }
    return ListView.separated(
      shrinkWrap: true,
      itemCount: _epochs.length + (_error == null ? 0 : 1),
      separatorBuilder: (_, _) => const Divider(height: 1),
      itemBuilder: (context, index) {
        if (index == 0 && _error != null) {
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(_error!, style: TextStyle(color: scheme.error)),
          );
        }
        final info = _epochs[index - (_error == null ? 0 : 1)];
        final created = info.createdAt == null
            ? ''
            : ' · ${info.createdAt!.toLocal().toIso8601String()}';
        return ListTile(
          dense: true,
          leading: Icon(
            info.isComplete
                ? Icons.verified_user_outlined
                : Icons.warning_amber_rounded,
            size: 20,
            color: info.isComplete ? scheme.primary : scheme.error,
          ),
          title: Text(
            'AES-256-GCM · epoch ${info.epoch} · ${info.keyId.split(':').first}$created',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                info.envelopeMemberIds.map(_memberLabel).join(', '),
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
              if (info.missingMemberIds.isNotEmpty)
                Text(
                  'missing: ${info.missingMemberIds.map(_memberLabel).join(', ')}',
                  style: TextStyle(color: scheme.error),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
            ],
          ),
        );
      },
    );
  }
}
