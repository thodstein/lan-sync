/// Экран LAN-чата: обмен сообщениями между сопряжёнными устройствами по E2EE.
library;

import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/database/app_database.dart';
import '../../sync/chat/lan_chat_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key});

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  final TextEditingController _controller = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final FocusNode _focusNode = FocusNode();
  bool _sending = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final services = ref.read(appServicesProvider);
      unawaited(services.db.setKv(KvKeys.chatUnread, '0'));
      unawaited(services.chat.flushPendingMessages());
    });
  }

  @override
  void dispose() {
    _controller.dispose();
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

  void _afterSendResult(ChatMessageRow message) {
    if (message.status == 'pending') {
      _snack('Сообщение в очереди — отправится автоматически при подключении к устройству.');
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
      final message = await services.chat.sendMessage(text);
      _controller.clear();
      if (mounted) {
        _focusNode.requestFocus();
      }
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
    if (_sending) {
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
      setState(() => _sending = true);
      final services = ref.read(appServicesProvider);
      final message = await services.chat.sendAttachment(path, caption: caption);
      _controller.clear();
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
        content: const Text(
          'Все сообщения LAN-чата на этом устройстве будут удалены. На сопряжённом устройстве история сохранится.',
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
    await ref.read(appServicesProvider).chat.clearHistory();
    _snack('История чата очищена.');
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
      }
    });
    final messagesAsync = ref.watch(chatMessagesProvider);
    final messages = messagesAsync.asData?.value ?? const <ChatMessageRow>[];
    final reversed = messages.reversed.toList(growable: false);
    final hasConnection = services.engine.activeConnection != null;

    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Card(
            margin: EdgeInsets.zero,
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Row(
                children: <Widget>[
                  Icon(
                    hasConnection ? Icons.lock_rounded : Icons.lock_open_rounded,
                    color: hasConnection ? scheme.primary : scheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          'LAN-чат с сопряжёнными устройствами',
                          style: theme.textTheme.titleSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          hasConnection
                              ? 'Защищённое E2EE-соединение активно. Текст и вложения доставляются мгновенно.'
                              : 'Сообщения можно писать офлайн — они уйдут из очереди при подключении к сопряжённому устройству (нужна общая Wi-Fi сеть).',
                          style: theme.textTheme.bodySmall
                              ?.copyWith(color: scheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  OutlinedButton.icon(
                    onPressed: messages.isEmpty ? null : _clearHistory,
                    icon: const Icon(Icons.delete_sweep_outlined),
                    label: const Text('Очистить историю'),
                  ),
                ],
              ),
            ),
          ),
        ),
        Expanded(
          child: messagesAsync.hasError
              ? Center(child: Text('Ошибка загрузки чата: ${messagesAsync.error}'))
              : messages.isEmpty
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
                              'Пока нет сообщений. Напишите первое сообщение — оно придёт на сопряжённое устройство по E2EE-каналу.',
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
                        return _ChatBubble(
                          message: message,
                          onRetry: message.outgoing &&
                                  (message.status == 'failed' || message.status == 'pending')
                              ? () => unawaited(_retry(message))
                              : null,
                        );
                      },
                    ),
        ),
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: <Widget>[
                IconButton.filledTonal(
                  tooltip: 'Прикрепить файл',
                  onPressed: _sending ? null : _pickAttachment,
                  icon: const Icon(Icons.attach_file_rounded),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _controller,
                    focusNode: _focusNode,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.send,
                    onSubmitted: (_) => unawaited(_send()),
                    decoration: InputDecoration(
                      labelText: context.tr('Сообщение…'),
                      prefixIcon: Icon(Icons.chat_bubble_outline_rounded),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                FilledButton.icon(
                  onPressed: _sending ? null : _send,
                  icon: Icon(
                    _sending ? Icons.hourglass_top_rounded : Icons.send_rounded,
                  ),
                  label: const Text('Отправить'),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _ChatBubble extends StatelessWidget {
  const _ChatBubble({required this.message, this.onRetry});

  final ChatMessageRow message;
  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final outgoing = message.outgoing;
    final bubbleColor = outgoing ? scheme.primaryContainer : scheme.surfaceContainerHighest;
    final textColor = outgoing ? scheme.onPrimaryContainer : scheme.onSurface;
    final status = message.status;
    final pending = outgoing && status == 'pending';
    final failed = outgoing && status == 'failed';
    final attachmentLower = message.attachmentName.toLowerCase();
    final isImageAttachment = attachmentLower.endsWith('.jpg') ||
        attachmentLower.endsWith('.jpeg') ||
        attachmentLower.endsWith('.png') ||
        attachmentLower.endsWith('.gif') ||
        attachmentLower.endsWith('.webp') ||
        attachmentLower.endsWith('.bmp');
    final localAttachmentFile = message.attachmentPath.isEmpty
        ? null
        : File(message.attachmentPath);
    final hasLocalImage = isImageAttachment &&
        localAttachmentFile != null &&
        localAttachmentFile.existsSync();
    return Align(
      alignment: outgoing ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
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
            crossAxisAlignment:
                outgoing ? CrossAxisAlignment.end : CrossAxisAlignment.start,
            children: <Widget>[
              if (!outgoing && message.senderName.isNotEmpty)
                Text(
                  message.senderName,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.primary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              if (message.attachmentName.isNotEmpty) ...<Widget>[
                Container(
                  margin: const EdgeInsets.only(bottom: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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
                      if (hasLocalImage) ...<Widget>[
                        ClipRRect(
                          borderRadius: BorderRadius.circular(8),
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 260, maxHeight: 190),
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
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: textColor,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                                Text(
                                  '${formatBytes(message.attachmentSize)}'
                                  '${message.attachmentPath.isEmpty ? '' : '\n${message.attachmentPath}'}',
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: textColor.withValues(alpha: 0.75),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
              if (message.body.isNotEmpty)
                SelectableText(
                  message.body,
                  style: theme.textTheme.bodyMedium?.copyWith(color: textColor),
                ),
              const SizedBox(height: 4),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (pending) ...<Widget>[
                    Icon(Icons.schedule_rounded, size: 14, color: scheme.tertiary),
                    const SizedBox(width: 4),
                    Text(
                      'В очереди',
                      style: theme.textTheme.labelSmall?.copyWith(color: scheme.tertiary),
                    ),
                    const SizedBox(width: 6),
                  ] else if (failed) ...<Widget>[
                    Icon(Icons.error_outline_rounded, size: 14, color: scheme.error),
                    const SizedBox(width: 4),
                    Text(
                      'Ошибка отправки',
                      style: theme.textTheme.labelSmall?.copyWith(color: scheme.error),
                    ),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    formatDateTime(message.sentAt),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: textColor.withValues(alpha: 0.7),
                    ),
                  ),
                  if ((pending || failed) && onRetry != null) ...<Widget>[
                    const SizedBox(width: 4),
                    TextButton(
                      onPressed: onRetry,
                      style: TextButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: Size.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: const Text('Повторить'),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
