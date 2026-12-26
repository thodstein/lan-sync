/// Vault 3.0: вкладки Passkeys и защищённых заметок, диалог моста
/// автозаполнения в браузере и фонового мониторинга утечек.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../core/database/app_database.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

void _snack(BuildContext context, String message) {
  if (!context.mounted) {
    return;
  }
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(message)));
}

// ---------------------------------------------------------------------------
// Passkeys
// ---------------------------------------------------------------------------

class PasskeysTab extends ConsumerStatefulWidget {
  const PasskeysTab({super.key});

  @override
  ConsumerState<PasskeysTab> createState() => _PasskeysTabState();
}

class _PasskeysTabState extends ConsumerState<PasskeysTab> {
  List<PasskeyEntry>? _items;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final vault = ref.read(appServicesProvider).vault;
      if (!await vault.isInitialized()) {
        if (mounted) {
          setState(() => _items = const <PasskeyEntry>[]);
        }
        return;
      }
      final items = await vault.listPasskeys();
      if (mounted) {
        setState(() => _items = items);
      }
    } on VaultException {
      if (mounted) {
        setState(() => _items = const <PasskeyEntry>[]);
      }
    }
  }

  Future<void> _create() async {
    if (_busy) {
      return;
    }
    final rpController = TextEditingController();
    final rpNameController = TextEditingController();
    final userController = TextEditingController();
    final created = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.vpn_key_rounded),
        title: const Text('Новый passkey (ECDSA P-256)'),
        content: SizedBox(
          width: 440,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: rpController,
                autofocus: true,
                decoration: InputDecoration(
                  labelText: context.tr('Домен сайта (rpId)'),
                  hintText: 'example.com',
                  prefixIcon: const Icon(Icons.public_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: rpNameController,
                decoration: InputDecoration(
                  labelText: context.tr('Название сайта'),
                  prefixIcon: const Icon(Icons.badge_outlined),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: userController,
                decoration: InputDecoration(
                  labelText: context.tr('Логин / имя пользователя'),
                  prefixIcon: const Icon(Icons.person_outline_rounded),
                ),
              ),
              const SizedBox(height: 8),
              const Text(
                'Приватный ключ создаётся на устройстве и шифруется мастер-ключом Vault (AES-256-GCM). '
                'Наружу передаётся только публичный дескриптор.',
                style: TextStyle(fontSize: 12),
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
            child: const Text('Создать passkey'),
          ),
        ],
      ),
    );
    if (created != true || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await ref
          .read(appServicesProvider)
          .vault
          .createPasskey(
            rpId: rpController.text,
            rpName: rpNameController.text,
            username: userController.text,
          );
      await _reload();
      if (mounted) {
        _snack(context, 'Passkey создан и сохранён в Vault.');
      }
    } on VaultException catch (error) {
      if (mounted) {
        _snack(context, error.message);
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось создать passkey: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(PasskeyEntry entry) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить passkey?'),
        content: Text(
          '${entry.rpId} · ${entry.username} будет удалён из Vault без возможности восстановления.',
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
    if (confirmed != true || !mounted) {
      return;
    }
    await ref.read(appServicesProvider).vault.deletePasskey(entry.id);
    await _reload();
  }

  Future<String?> _askPasskeysPassphrase({
    required String title,
    required String hint,
  }) {
    return showDialog<String>(
      context: context,
      builder: (dialogContext) =>
          _PasskeysPassphraseDialog(title: title, hint: hint),
    );
  }

  Future<void> _exportPasskeys() async {
    if (_busy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    if (!await services.vault.isInitialized()) {
      if (mounted) {
        _snack(context, 'Сначала создайте хранилище паролей.');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final passphrase = await _askPasskeysPassphrase(
      title: 'Экспорт passkeys',
      hint:
          'Все passkeys будут зашифрованы парольной фразой (PBKDF2-HMAC-SHA256 + AES-256-GCM). '
          'Храните файл и фразу отдельно друг от друга.',
    );
    if (passphrase == null || passphrase.trim().isEmpty || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final payload = await services.vault.exportPasskeysEncrypted(
        passphrase: passphrase,
        deviceName: services.deviceName,
      );
      if (!mounted) {
        return;
      }
      final saved = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          icon: const Icon(Icons.lock_rounded),
          title: const Text('Зашифрованный экспорт passkeys'),
          content: SizedBox(
            width: 520,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  const Text(
                    'Передайте файл получателю, а парольную фразу — отдельным '
                    'защищённым каналом. Без фразы файл бесполезен.',
                  ),
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: Theme.of(dialogContext)
                          .colorScheme
                          .surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: SelectableText(
                      payload,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11,
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: <Widget>[
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: payload));
                          if (mounted) {
                            _snack(context, 'Конверт passkeys скопирован');
                          }
                        },
                        icon: const Icon(Icons.copy_rounded),
                        label: const Text('Копировать'),
                      ),
                      FilledButton.icon(
                        onPressed: () async {
                          try {
                            final stamp = DateTime.now()
                                .toIso8601String()
                                .replaceAll(RegExp(r'[^0-9]'), '')
                                .substring(0, 12);
                            final uri = await FilePicker.saveFile(
                              dialogTitle:
                                  'Сохранить зашифрованный файл passkeys',
                              fileName:
                                  'lan_sync_passkeys_$stamp.lsyncpasskeys',
                              bytes: Uint8List.fromList(utf8.encode(payload)),
                              mimeType: 'application/json',
                            );
                            if (uri != null && mounted) {
                              _snack(context, 'Файл сохранён: $uri');
                            }
                          } catch (error) {
                            if (mounted) {
                              _snack(
                                context,
                                'Не удалось сохранить файл: $error',
                              );
                            }
                          }
                        },
                        icon: const Icon(Icons.save_alt_rounded),
                        label: const Text('Сохранить в файл'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          actions: <Widget>[
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Готово'),
            ),
          ],
        ),
      );
      if (saved == true && mounted) {
        _snack(context, 'Passkeys экспортированы в зашифрованный конверт.');
      }
    } on VaultException catch (error) {
      if (mounted) {
        _snack(context, error.message);
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось экспортировать passkeys: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _importPasskeys() async {
    if (_busy) {
      return;
    }
    final services = ref.read(appServicesProvider);
    if (!await services.vault.isInitialized()) {
      if (mounted) {
        _snack(context, 'Сначала создайте хранилище паролей.');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final payloadController = TextEditingController();
    final phraseController = TextEditingController();
    final data = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.input_rounded),
        title: const Text('Импорт passkeys'),
        content: SizedBox(
          width: 500,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                TextField(
                  controller: payloadController,
                  minLines: 3,
                  maxLines: 5,
                  autocorrect: false,
                  decoration: InputDecoration(
                    labelText: context.tr('Зашифрованный конверт passkeys'),
                    prefixIcon: const Icon(Icons.description_outlined),
                  ),
                ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: () async {
                      try {
                        final file = await FilePicker.pickFile(
                          dialogTitle: 'Выберите файл .lsyncpasskeys',
                          type: FileType.custom,
                          allowedExtensions: const <String>[
                            'lsyncpasskeys',
                            'json',
                            'txt',
                          ],
                        );
                        if (file == null) {
                          return;
                        }
                        final bytes = await file.readAsBytes();
                        if (!dialogContext.mounted) {
                          return;
                        }
                        payloadController.text = utf8.decode(
                          bytes,
                          allowMalformed: true,
                        );
                      } catch (error) {
                        if (mounted) {
                          _snack(context, 'Не удалось прочитать файл: $error');
                        }
                      }
                    },
                    icon: const Icon(Icons.folder_open_rounded),
                    label: const Text('Выбрать файл'),
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  controller: phraseController,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: context.tr('Парольная фраза'),
                    prefixIcon: const Icon(Icons.key_rounded),
                  ),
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
          FilledButton(
            onPressed: () => Navigator.of(dialogContext)
                .pop(<String>[payloadController.text, phraseController.text]),
            child: const Text('Импортировать'),
          ),
        ],
      ),
    );
    payloadController.dispose();
    phraseController.dispose();
    if (data == null || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      final result = await services.vault.importPasskeysEncrypted(
        data[0],
        passphrase: data[1],
      );
      await _reload();
      if (mounted) {
        _snack(
          context,
          'Импортировано passkeys: ${result.imported}, '
          'пропущено: ${result.skipped} из ${result.total}.',
        );
      }
    } on VaultException catch (error) {
      if (mounted) {
        _snack(context, error.message);
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось импортировать passkeys: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _exportDescriptor(PasskeyEntry entry) async {
    try {
      final json = await ref
          .read(appServicesProvider)
          .vault
          .exportPasskeyDescriptor(entry.id);
      await Clipboard.setData(ClipboardData(text: json));
      if (mounted) {
        _snack(
          context,
          'Публичный дескриптор passkey скопирован в буфер обмена.',
        );
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось экспортировать дескриптор: $error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final items = _items;
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                'Passkeys хранятся локально в зашифрованном виде (ECDSA P-256, AES-256-GCM). '
                'Публичный дескриптор можно скопировать, а все passkeys — экспортировать в зашифрованный файл.',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: <Widget>[
                  FilledButton.icon(
                    onPressed: _busy ? null : _create,
                    icon: const Icon(Icons.add_rounded),
                    label: const Text('Создать passkey'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _exportPasskeys,
                    icon: const Icon(Icons.lock_rounded, size: 18),
                    label: const Text('Экспорт passkeys'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _importPasskeys,
                    icon: const Icon(Icons.file_download_outlined, size: 18),
                    label: const Text('Импорт passkeys'),
                  ),
                ],
              ),
            ],
          ),
        ),
        Expanded(
          child: items == null
              ? const Center(child: CircularProgressIndicator())
              : items.isEmpty
              ? Center(
                  child: Text(
                    'Passkeys пока нет. Создайте первый ключ — он появится здесь.',
                    style: theme.textTheme.bodyMedium,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final entry = items[index];
                    return Card(
                      margin: EdgeInsets.zero,
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: scheme.primaryContainer,
                          child: Icon(
                            Icons.vpn_key_rounded,
                            color: scheme.onPrimaryContainer,
                          ),
                        ),
                        title: Text(
                          entry.rpName.isEmpty
                              ? entry.rpId
                              : '${entry.rpName} (${entry.rpId})',
                        ),
                        subtitle: Text(
                          '${entry.username} · ${entry.algorithm} · подписей: ${entry.signCount}\n'
                          'Создан: ${formatDateTime(entry.createdAt.toLocal())}',
                          style: theme.textTheme.bodySmall,
                        ),
                        isThreeLine: true,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              tooltip: 'Копировать публичный дескриптор',
                              icon: const Icon(Icons.copy_rounded, size: 18),
                              onPressed: () =>
                                  unawaited(_exportDescriptor(entry)),
                            ),
                            IconButton(
                              tooltip: context.tr('Удалить'),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 20,
                              ),
                              onPressed: () => unawaited(_delete(entry)),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

class _PasskeysPassphraseDialog extends StatefulWidget {
  const _PasskeysPassphraseDialog({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  State<_PasskeysPassphraseDialog> createState() =>
      _PasskeysPassphraseDialogState();
}

class _PasskeysPassphraseDialogState extends State<_PasskeysPassphraseDialog> {
  final TextEditingController _controller = TextEditingController();
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      icon: const Icon(Icons.lock_outline_rounded),
      title: Text(widget.title),
      content: SizedBox(
        width: 420,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Text(widget.hint),
            const SizedBox(height: 10),
            TextField(
              controller: _controller,
              autofocus: true,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                labelText: context.tr('Парольная фраза (минимум 8 символов)'),
                prefixIcon: const Icon(Icons.key_rounded),
                suffixIcon: IconButton(
                  tooltip: _obscure
                      ? context.tr('Показать фразу')
                      : context.tr('Скрыть фразу'),
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(_controller.text),
          child: const Text('Продолжить'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Защищённые заметки
// ---------------------------------------------------------------------------

class _NoteTemplate {
  const _NoteTemplate({
    required this.title,
    required this.icon,
    required this.content,
  });

  final String title;
  final IconData icon;
  final String content;
}

const List<_NoteTemplate> _noteTemplates = <_NoteTemplate>[
  _NoteTemplate(
    title: 'Wi-Fi',
    icon: Icons.wifi_rounded,
    content: 'Сеть (SSID):\nПароль:\nТип шифрования: WPA2/WPA3\nГостевая сеть:',
  ),
  _NoteTemplate(
    title: 'Банковская карта',
    icon: Icons.credit_card_rounded,
    content: 'Банк:\nНомер карты:\nСрок действия:\nCVV:\nPIN:\nТелефон банка:',
  ),
  _NoteTemplate(
    title: 'Документы',
    icon: Icons.badge_outlined,
    content: 'Паспорт:\nСНИЛС/ИНН:\nВодительское удостоверение:\nПолис:',
  ),
  _NoteTemplate(
    title: 'Сервер',
    icon: Icons.dns_outlined,
    content: 'Хост:\nПорт:\nПользователь:\nКлюч/пароль:\nКоманда подключения:',
  ),
  _NoteTemplate(
    title: 'Восстановление',
    icon: Icons.build_circle_outlined,
    content: 'Устройство:\nДата покупки:\nГарантия до:\nСерийный номер:\nКонтакты сервиса:',
  ),
];

class VaultNotesTab extends ConsumerStatefulWidget {
  const VaultNotesTab({super.key});

  @override
  ConsumerState<VaultNotesTab> createState() => _VaultNotesTabState();
}

class _VaultNotesTabState extends ConsumerState<VaultNotesTab> {
  List<VaultNote>? _notes;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    try {
      final vault = ref.read(appServicesProvider).vault;
      if (!await vault.isInitialized()) {
        if (mounted) {
          setState(() => _notes = const <VaultNote>[]);
        }
        return;
      }
      final notes = await vault.listNotes();
      if (mounted) {
        setState(() => _notes = notes);
      }
    } on VaultException {
      if (mounted) {
        setState(() => _notes = const <VaultNote>[]);
      }
    }
  }

  Future<void> _edit([VaultNote? note, _NoteTemplate? template]) async {
    if (_busy) {
      return;
    }
    final vault = ref.read(appServicesProvider).vault;
    String initialContent = template == null
        ? ''
        : context.tr(template.content);
    if (note != null) {
      try {
        initialContent = await vault.revealNoteContent(note.id);
      } catch (error) {
        if (mounted) {
          _snack(context, 'Не удалось расшифровать заметку: $error');
        }
        return;
      }
    }
    if (!mounted) {
      return;
    }
    final titleController = TextEditingController(
      text: note?.title ?? (template == null ? '' : context.tr(template.title)),
    );
    final contentController = TextEditingController(text: initialContent);
    final saved = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        icon: const Icon(Icons.sticky_note_2_outlined),
        title: Text(note == null ? 'Новая защищённая заметка' : 'Заметка'),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              TextField(
                controller: titleController,
                autofocus: note == null,
                decoration: InputDecoration(
                  labelText: context.tr('Название'),
                  prefixIcon: const Icon(Icons.title_rounded),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: contentController,
                minLines: 6,
                maxLines: 14,
                decoration: InputDecoration(
                  labelText: context.tr('Содержимое (шифруется AES-256-GCM)'),
                  alignLabelWithHint: true,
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
      ),
    );
    if (saved != true || !mounted) {
      return;
    }
    setState(() => _busy = true);
    try {
      await vault.saveNote(
        id: note?.id,
        title: titleController.text,
        content: contentController.text,
        isFavorite: note?.isFavorite ?? false,
      );
      await _reload();
      if (mounted) {
        _snack(context, 'Заметка сохранена в зашифрованном виде.');
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось сохранить заметку: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _delete(VaultNote note) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Удалить заметку?'),
        content: Text(
          'Заметка «${note.title}» и её вложения будут удалены без возможности восстановления.',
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
    if (confirmed != true || !mounted) {
      return;
    }
    await ref.read(appServicesProvider).vault.deleteNote(note.id);
    await _reload();
  }

  Future<void> _addAttachment(VaultNote note) async {
    try {
      final picked = await FilePicker.pickFile(
        dialogTitle: 'Вложение к защищённой заметке',
      );
      final path = picked?.path;
      if (path == null || path.isEmpty || !mounted) {
        return;
      }
      final bytes = await File(path).readAsBytes();
      if (bytes.length > 25 * 1024 * 1024) {
        if (mounted) {
          _snack(context, 'Вложение больше 25 МБ не поддерживается.');
        }
        return;
      }
      await ref
          .read(appServicesProvider)
          .vault
          .addNoteAttachment(
            noteId: note.id,
            name: p.basename(path),
            bytes: bytes,
            mimeType: _guessMimeType(path),
          );
      if (mounted) {
        _snack(context, 'Вложение зашифровано и добавлено к заметке.');
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось добавить вложение: $error');
      }
    }
  }

  String _guessMimeType(String path) {
    final ext = p.extension(path).toLowerCase();
    switch (ext) {
      case '.png':
        return 'image/png';
      case '.jpg':
      case '.jpeg':
        return 'image/jpeg';
      case '.pdf':
        return 'application/pdf';
      case '.txt':
      case '.md':
        return 'text/plain';
      case '.json':
        return 'application/json';
      default:
        return 'application/octet-stream';
    }
  }

  Future<void> _openAttachments(VaultNote note) async {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (context, setDialogState) {
            Future<List<VaultNoteAttachment>> loader() => ref
                .read(appServicesProvider)
                .vault
                .listNoteAttachments(note.id);
            return AlertDialog(
              icon: const Icon(Icons.attach_file_rounded),
              title: Text(
                'Вложения · ${note.title}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              content: SizedBox(
                width: 520,
                height: 360,
                child: FutureBuilder<List<VaultNoteAttachment>>(
                  future: loader(),
                  builder: (context, snapshot) {
                    final items =
                        snapshot.data ?? const <VaultNoteAttachment>[];
                    if (snapshot.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    if (items.isEmpty) {
                      return const Center(child: Text('Вложений пока нет'));
                    }
                    return ListView.separated(
                      itemCount: items.length,
                      separatorBuilder: (_, _) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return ListTile(
                          dense: true,
                          leading: const Icon(Icons.lock_outline_rounded),
                          title: Text(item.name),
                          subtitle: Text(
                            '${item.mimeType} · ${formatBytes(item.size)} · ${formatDateTime(item.createdAt.toLocal())}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              IconButton(
                                tooltip:
                                    'Извлечь (расшифровать во временную папку)',
                                icon: const Icon(
                                  Icons.file_download_outlined,
                                  size: 20,
                                ),
                                onPressed: () async {
                                  try {
                                    final bytes = await ref
                                        .read(appServicesProvider)
                                        .vault
                                        .readNoteAttachment(item.id);
                                    final base = await getTemporaryDirectory();
                                    final dir = Directory(
                                      p.join(base.path, 'lan_sync_vault_notes'),
                                    );
                                    await dir.create(recursive: true);
                                    final out = File(
                                      p.join(dir.path, item.name),
                                    );
                                    await out.writeAsBytes(bytes, flush: true);
                                    if (context.mounted) {
                                      _snack(
                                        context,
                                        'Файл расшифрован: ${out.path}',
                                      );
                                    }
                                  } catch (error) {
                                    if (context.mounted) {
                                      _snack(
                                        context,
                                        'Не удалось расшифровать вложение: $error',
                                      );
                                    }
                                  }
                                },
                              ),
                              IconButton(
                                tooltip: context.tr('Удалить'),
                                icon: const Icon(
                                  Icons.delete_outline_rounded,
                                  size: 20,
                                ),
                                onPressed: () async {
                                  await ref
                                      .read(appServicesProvider)
                                      .vault
                                      .deleteNoteAttachment(item.id);
                                  setDialogState(() {});
                                },
                              ),
                            ],
                          ),
                        );
                      },
                    );
                  },
                ),
              ),
              actions: <Widget>[
                OutlinedButton.icon(
                  onPressed: () async {
                    await _addAttachment(note);
                    if (dialogContext.mounted) {
                      setDialogState(() {});
                    }
                  },
                  icon: const Icon(Icons.add_rounded),
                  label: const Text('Добавить вложение'),
                ),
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final notes = _notes;
    return Column(
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  'Защищённые заметки и вложения шифруются мастер-ключом Vault (AES-256-GCM) и хранятся только на устройстве.',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              PopupMenuButton<_NoteTemplate>(
                tooltip: context.tr('Шаблоны заметок'),
                icon: const Icon(Icons.auto_awesome_rounded),
                onSelected: (template) => unawaited(_edit(null, template)),
                itemBuilder: (menuContext) => <PopupMenuEntry<_NoteTemplate>>[
                  for (final template in _noteTemplates)
                    PopupMenuItem<_NoteTemplate>(
                      value: template,
                      child: ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(template.icon, size: 20),
                        title: Text(context.tr(template.title)),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 6),
              FilledButton.icon(
                onPressed: _busy ? null : () => _edit(),
                icon: const Icon(Icons.add_rounded),
                label: const Text('Новая заметка'),
              ),
            ],
          ),
        ),
        Expanded(
          child: notes == null
              ? const Center(child: CircularProgressIndicator())
              : notes.isEmpty
              ? Center(
                  child: Text(
                    'Защищённых заметок пока нет.',
                    style: theme.textTheme.bodyMedium,
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.all(16),
                  itemCount: notes.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 6),
                  itemBuilder: (context, index) {
                    final note = notes[index];
                    return Card(
                      margin: EdgeInsets.zero,
                      child: ListTile(
                        leading: CircleAvatar(
                          backgroundColor: scheme.secondaryContainer,
                          child: Icon(
                            Icons.sticky_note_2_outlined,
                            color: scheme.onSecondaryContainer,
                          ),
                        ),
                        title: Text(note.title),
                        subtitle: Text(
                          'Обновлена: ${formatDateTime(note.updatedAt.toLocal())}',
                          style: theme.textTheme.bodySmall,
                        ),
                        onTap: () => unawaited(_edit(note)),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            IconButton(
                              tooltip: 'Вложения',
                              icon: const Icon(
                                Icons.attach_file_rounded,
                                size: 20,
                              ),
                              onPressed: () =>
                                  unawaited(_openAttachments(note)),
                            ),
                            IconButton(
                              tooltip: context.tr('Удалить'),
                              icon: const Icon(
                                Icons.delete_outline_rounded,
                                size: 20,
                              ),
                              onPressed: () => unawaited(_delete(note)),
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Диалог: мост автозаполнения в браузере + фоновый мониторинг утечек
// ---------------------------------------------------------------------------

class VaultBridgeDialog extends ConsumerStatefulWidget {
  const VaultBridgeDialog({super.key});

  @override
  ConsumerState<VaultBridgeDialog> createState() => _VaultBridgeDialogState();
}

class _VaultBridgeDialogState extends ConsumerState<VaultBridgeDialog> {
  bool _loaded = false;
  bool _enabled = false;
  bool _busy = false;
  bool _showToken = false;
  bool _breachEnabled = false;
  bool _breachBusy = false;
  String _token = '';
  String _url = '';
  DateTime? _lastCheck;
  List<BreachedPasswordInfo> _findings = const <BreachedPasswordInfo>[];
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    final services = ref.read(appServicesProvider);
    try {
      final enabled = await services.vaultBridge.isEnabled();
      final token = await services.vaultBridge.token();
      final breachEnabled = await services.vault.isBreachMonitorEnabled();
      final lastCheck = await services.vault.lastBreachCheckAt();
      final findings = await services.vault.lastBreachFindings();
      if (!mounted) {
        return;
      }
      setState(() {
        _enabled = enabled;
        _token = token;
        _url = services.vaultBridge.bridgeUrl;
        _breachEnabled = breachEnabled;
        _lastCheck = lastCheck;
        _findings = findings;
        _loaded = true;
        _error = null;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = '$error';
          _loaded = true;
        });
      }
    }
  }

  Future<void> _toggleBridge(bool value) async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final service = ref.read(appServicesProvider).vaultBridge;
      final token = await service.setEnabled(value);
      if (mounted) {
        setState(() {
          _enabled = value;
          _token = token;
        });
        _snack(
          context,
          value
              ? 'Мост автозаполнения включён на 127.0.0.1:${VaultBridgeServicePorts.port}.'
              : 'Мост автозаполнения выключен.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось запустить мост: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _regenerateToken() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    try {
      final token = await ref
          .read(appServicesProvider)
          .vaultBridge
          .regenerateToken();
      if (mounted) {
        setState(() => _token = token);
        _snack(
          context,
          'Токен моста обновлён — старое значение в расширении больше не действует.',
        );
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = '$error');
      }
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _toggleBreachMonitor(bool value) async {
    try {
      final vault = ref.read(appServicesProvider).vault;
      await vault.setBreachMonitorEnabled(value);
      if (mounted) {
        setState(() => _breachEnabled = value);
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Не удалось изменить настройку: $error');
      }
    }
  }

  Future<void> _runBreachCheck() async {
    if (_breachBusy) {
      return;
    }
    setState(() => _breachBusy = true);
    try {
      final findings = await ref
          .read(appServicesProvider)
          .vault
          .runBackgroundBreachCheck();
      final lastCheck = await ref
          .read(appServicesProvider)
          .vault
          .lastBreachCheckAt();
      if (mounted) {
        setState(() {
          _findings = findings;
          _lastCheck = lastCheck;
        });
        _snack(
          context,
          findings.isEmpty
              ? 'Проверка HIBP завершена: скомпрометированных паролей не найдено.'
              : 'Найдено паролей в утечках: ${findings.length}. Смените их как можно скорее.',
        );
      }
    } on VaultException catch (error) {
      if (mounted) {
        _snack(context, error.message);
      }
    } catch (error) {
      if (mounted) {
        _snack(context, 'Ошибка проверки HIBP: $error');
      }
    } finally {
      if (mounted) {
        setState(() => _breachBusy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.extension_rounded),
      title: const Text('Автозаполнение в браузере и мониторинг утечек'),
      content: SizedBox(
        width: 640,
        height: 520,
        child: !_loaded
            ? const Center(child: CircularProgressIndicator())
            : SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      'Мост Vault для расширения Chrome/Edge/Firefox',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Расширение из папки browser_extension обращается к локальному мосту на 127.0.0.1:${VaultBridgeServicePorts.port} '
                      'и подставляет логины/пароли в формы входа. Мост слушает только loopback и требует токен.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Включить мост автозаполнения'),
                      value: _enabled,
                      onChanged: _busy
                          ? null
                          : (value) => unawaited(_toggleBridge(value)),
                    ),
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: SelectableText(
                            'URL: $_url\nТокен: ${_showToken ? _token : maskSecret(_token)}',
                            style: const TextStyle(
                              fontFamily: 'monospace',
                              fontSize: 12,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: _showToken
                              ? context.tr('Скрыть')
                              : context.tr('Показать'),
                          icon: Icon(
                            _showToken
                                ? Icons.visibility_off_rounded
                                : Icons.visibility_rounded,
                            size: 18,
                          ),
                          onPressed: () =>
                              setState(() => _showToken = !_showToken),
                        ),
                        IconButton(
                          tooltip: 'Копировать токен',
                          icon: const Icon(Icons.copy_rounded, size: 18),
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: _token),
                            );
                            if (context.mounted) {
                              _snack(context, 'Токен скопирован.');
                            }
                          },
                        ),
                        IconButton(
                          tooltip: 'Копировать URL и токен',
                          icon: const Icon(Icons.copy_all_rounded, size: 18),
                          onPressed: () async {
                            await Clipboard.setData(
                              ClipboardData(text: 'URL: $_url\nТокен: $_token'),
                            );
                            if (context.mounted) {
                              _snack(context, 'URL и токен скопированы.');
                            }
                          },
                        ),
                      ],
                    ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton.icon(
                        onPressed: _busy ? null : _regenerateToken,
                        icon: const Icon(Icons.refresh_rounded),
                        label: const Text('Обновить токен'),
                      ),
                    ),
                    const Divider(height: 26),
                    Text(
                      'Фоновый мониторинг утечек (Have I Been Pwned, k-anonymity)',
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Проверка отправляет только первые 5 символов SHA-1 хеша пароля. При включённом мониторинге проверка выполняется автоматически (не чаще раза в 24 часа) и пишет сводку в журнал.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Фоновая проверка утечек'),
                      subtitle: _lastCheck == null
                          ? const Text('Ещё не выполнялась')
                          : Text(
                              'Последняя проверка: ${formatDateTime(_lastCheck!.toLocal())}',
                            ),
                      value: _breachEnabled,
                      onChanged: (value) =>
                          unawaited(_toggleBreachMonitor(value)),
                    ),
                    FilledButton.tonalIcon(
                      onPressed: _breachBusy ? null : _runBreachCheck,
                      icon: Icon(
                        _breachBusy
                            ? Icons.hourglass_top_rounded
                            : Icons.gpp_maybe_outlined,
                      ),
                      label: Text(
                        _breachBusy ? 'Проверка…' : 'Проверить сейчас',
                      ),
                    ),
                    if (_findings.isNotEmpty) ...<Widget>[
                      const SizedBox(height: 10),
                      Text(
                        'Найдено в утечках: ${_findings.length}',
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: scheme.error,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final item in _findings.take(10))
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 2),
                          child: Text(
                            '• ${item.title.isEmpty ? 'Без названия' : item.title} (${item.username}) — встречался ${item.count} раз',
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                    ],
                    if (_error != null) ...<Widget>[
                      const SizedBox(height: 10),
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
        FilledButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Закрыть'),
        ),
      ],
    );
  }
}

/// Локальная константа порта моста (чтобы не тянуть сетевой сервис в UI).
class VaultBridgeServicePorts {
  static const int port = 48731;
}
