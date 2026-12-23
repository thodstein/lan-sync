/// Диалог быстрой отправки файлов и текста без сопряжения (LocalSend-style).
library;

import 'dart:async';
import 'dart:io' show Platform;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../network/quickshare/quick_share_service.dart';
import '../l10n_ui.dart';
import '../providers.dart';
import '../ui_formatters.dart';

class QuickShareDialog extends ConsumerStatefulWidget {
  const QuickShareDialog({super.key, this.service});

  final QuickShareService? service;

  @override
  ConsumerState<QuickShareDialog> createState() => _QuickShareDialogState();
}

class _QuickShareDialogState extends ConsumerState<QuickShareDialog> {
  QuickShareService? _service;
  bool _ownsService = false;
  StreamSubscription<QuickShareEvent>? _subscription;
  Timer? _countdownTimer;

  int _mode = 0;
  bool _busy = false;

  // Режим приёма.
  QuickShareReceivingSession? _receiving;
  Duration _remaining = Duration.zero;
  final List<Map<String, dynamic>> _receivedFiles = <Map<String, dynamic>>[];
  String _receivedText = '';
  String? _receiveError;
  QuickShareSendProgress? _receiveProgress;

  // Режим отправки.
  bool _discovering = false;
  List<QuickShareReceiver> _receivers = const <QuickShareReceiver>[];
  String _targetHost = '';
  int _targetPort = 0;
  String _targetSid = '';
  final TextEditingController _pinController = TextEditingController();
  final TextEditingController _codeController = TextEditingController();
  final TextEditingController _textController = TextEditingController();
  final List<String> _sendFiles = <String>[];
  bool _sending = false;
  QuickShareSendProgress? _sendProgress;
  String? _sendError;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_service != null) {
      return;
    }
    final services = ref.read(appServicesProvider);
    final provided = widget.service;
    if (provided != null) {
      _service = provided;
      _ownsService = false;
    } else {
      _service = QuickShareService(
        deviceName: services.deviceName,
        platform: services.isAndroid
            ? 'android'
            : (services.isWindows ? 'windows' : 'unknown'),
      );
      _ownsService = true;
    }
    _subscription = _service!.events.listen(_onEvent);
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    unawaited(_subscription?.cancel());
    _pinController.dispose();
    _codeController.dispose();
    _textController.dispose();
    final service = _service;
    if (service != null && !service.isDisposed) {
      if (_ownsService) {
        unawaited(service.dispose());
      } else if (service.isReceiving) {
        unawaited(service.closeReceiving());
      }
    }
    super.dispose();
  }

  void _snack(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  void _onEvent(QuickShareEvent event) {
    if (!mounted) {
      return;
    }
    switch (event.type) {
      case 'fileReceived':
        setState(() {
          _receivedFiles.insert(0, Map<String, dynamic>.from(event.data));
          _receiveProgress = null;
        });
        _snack('Файл получен: ${event.data['name'] ?? ''}');
      case 'textReceived':
        setState(() => _receivedText = '${event.data['text'] ?? ''}');
        _snack('Текст получен');
      case 'progress':
        if (event.data['direction'] == 'receive') {
          final map = event.data;
          if (map['done'] == true) {
            setState(() => _receiveProgress = null);
          } else {
            setState(() {
              _receiveProgress = QuickShareSendProgress(
                name: '${map['name'] ?? ''}',
                sentBytes: (map['sentBytes'] as num?)?.toInt() ?? 0,
                totalBytes: (map['totalBytes'] as num?)?.toInt() ?? 0,
                completedFiles: (map['completedFiles'] as num?)?.toInt() ?? 0,
                totalFiles: (map['totalFiles'] as num?)?.toInt() ?? 0,
                direction: 'receive',
              );
            });
          }
        }
      case 'sessionClosed':
        _countdownTimer?.cancel();
        setState(() {
          _receiving = null;
          _remaining = Duration.zero;
          _receiveProgress = null;
          if (event.data['reason'] == 'timeout') {
            _receiveError = 'Время приёма истекло — сессия закрыта.';
          }
        });
      case 'error':
        final message = '${event.data['message'] ?? 'Ошибка сессии'}';
        setState(() => _receiveError = message);
        _snack(message);
    }
  }

  Future<void> _startReceiving() async {
    final service = _service;
    if (service == null || _busy) {
      return;
    }
    setState(() {
      _busy = true;
      _receiveError = null;
      _receivedFiles.clear();
      _receivedText = '';
      _receiveProgress = null;
    });
    try {
      final session = await service.openForReceiving();
      if (!mounted) {
        return;
      }
      setState(() {
        _receiving = session;
        _remaining = session.expiresAt.difference(DateTime.now().toUtc());
      });
      if (_remaining.isNegative) {
        _remaining = Duration.zero;
      }
      _countdownTimer?.cancel();
      _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted || _receiving == null) {
          return;
        }
        final left = _receiving!.expiresAt.difference(DateTime.now().toUtc());
        if (left.isNegative) {
          _countdownTimer?.cancel();
          unawaited(service.closeReceiving(reason: 'timeout'));
          return;
        }
        setState(() => _remaining = left);
      });
    } on QuickShareException catch (error) {
      setState(() => _receiveError = error.message);
    } catch (error) {
      setState(() => _receiveError = '$error');
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  Future<void> _stopReceiving() async {
    final service = _service;
    if (service == null) {
      return;
    }
    _countdownTimer?.cancel();
    await service.closeReceiving();
    if (mounted) {
      setState(() {
        _receiving = null;
        _remaining = Duration.zero;
      });
    }
  }

  Future<void> _discover() async {
    final service = _service;
    if (service == null || _discovering) {
      return;
    }
    setState(() {
      _discovering = true;
      _sendError = null;
    });
    try {
      final receivers = await service.discover(
        timeout: const Duration(seconds: 3),
      );
      if (!mounted) {
        return;
      }
      setState(() => _receivers = receivers);
      if (receivers.isEmpty) {
        _snack('Открытые для приёма устройства не найдены');
      }
    } catch (error) {
      if (mounted) {
        setState(() => _sendError = '$error');
      }
    } finally {
      if (mounted) {
        setState(() => _discovering = false);
      }
    }
  }

  void _selectReceiver(QuickShareReceiver receiver) {
    setState(() {
      _targetHost = receiver.host;
      _targetPort = receiver.port;
      _targetSid = receiver.sessionId;
      _sendError = null;
    });
  }

  void _applyTarget(QuickShareTarget target) {
    setState(() {
      _targetHost = target.host;
      _targetPort = target.port;
      _targetSid = target.sessionId;
      _pinController.text = target.pin;
      _sendError = null;
    });
  }

  Future<void> _applyCode() async {
    try {
      final target = parseQuickShareTargetFromInput(_codeController.text);
      _applyTarget(target);
      _snack('Данные получателя заполнены');
    } on QuickShareException catch (error) {
      _snack(error.message);
    }
  }

  Future<void> _scanQr() async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      _snack('Сканер QR доступен на Android');
      return;
    }
    final raw = await showDialog<String>(
      context: context,
      builder: (_) => const _QuickQrScanDialog(),
    );
    if (raw == null || raw.trim().isEmpty || !mounted) {
      return;
    }
    _codeController.text = raw.trim();
    try {
      _applyTarget(parseQuickShareTargetFromInput(raw));
      _snack('QR-код распознан');
    } on QuickShareException catch (error) {
      _snack(error.message);
    }
  }

  Future<void> _pickFiles() async {
    try {
      final result = await FilePicker.pickFiles(
        dialogTitle: 'Выберите файлы для быстрой отправки',
      );
      if (!mounted) {
        return;
      }
      final paths = result
          .map((file) => file.path)
          .whereType<String>()
          .where((path) => path.trim().isNotEmpty)
          .toList(growable: false);
      if (paths.isEmpty) {
        return;
      }
      setState(() {
        for (final path in paths) {
          if (!_sendFiles.contains(path)) {
            _sendFiles.add(path);
          }
        }
        _sendError = null;
      });
    } catch (error) {
      _snack('Не удалось выбрать файлы: $error');
    }
  }

  Future<void> _send() async {
    final service = _service;
    if (service == null || _sending) {
      return;
    }
    if (_targetHost.isEmpty || _targetPort <= 0 || _targetSid.isEmpty) {
      _snack('Выберите устройство или вставьте код из QR');
      return;
    }
    final pin = _pinController.text.trim();
    if (!RegExp(r'^\d{4,8}$').hasMatch(pin)) {
      _snack('Введите PIN из 6 цифр');
      return;
    }
    final text = _textController.text;
    if (_sendFiles.isEmpty && text.trim().isEmpty) {
      _snack('Выберите файлы или введите текст');
      return;
    }
    final services = ref.read(appServicesProvider);
    setState(() {
      _sending = true;
      _sendError = null;
      _sendProgress = null;
    });
    try {
      final result = await service.send(
        target: QuickShareTarget(
          host: _targetHost,
          port: _targetPort,
          sessionId: _targetSid,
          pin: pin,
        ),
        filePaths: List<String>.of(_sendFiles),
        text: text,
        senderName: services.deviceName,
        senderPlatform: services.isAndroid
            ? 'android'
            : (services.isWindows ? 'windows' : 'unknown'),
        onProgress: (progress) {
          if (mounted) {
            setState(() => _sendProgress = progress);
          }
        },
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _sendFiles.clear();
        _textController.clear();
        _sendProgress = null;
      });
      final parts = <String>[
        if (result.sentFiles.isNotEmpty) 'файлов: ${result.sentFiles.length}',
        if (result.sentText) 'текст',
      ];
      _snack('Отправлено${parts.isEmpty ? '' : ' (${parts.join(', ')})'}');
    } on QuickShareException catch (error) {
      if (mounted) {
        setState(() => _sendError = error.message);
      }
    } catch (error) {
      if (mounted) {
        setState(() => _sendError = '$error');
      }
    } finally {
      if (mounted) {
        setState(() => _sending = false);
      }
    }
  }

  String _formatRemaining(Duration duration) {
    final total = duration.inSeconds;
    final minutes = (total ~/ 60).toString().padLeft(2, '0');
    final seconds = (total % 60).toString().padLeft(2, '0');
    return '$minutes:$seconds';
  }

  Widget _buildReceiveTab(ThemeData theme, ColorScheme scheme) {
    final session = _receiving;
    if (session == null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Text(
            'Откройте временный приём на 5 минут: рядом стоящее устройство '
            'найдёт его по Wi-Fi или отсканирует QR-код и отправит файлы '
            'и текст без сопряжения.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 14),
          FilledButton.icon(
            onPressed: _busy ? null : _startReceiving,
            icon: const Icon(Icons.wifi_tethering_rounded),
            label: const Text('Открыт для приёма · 5:00'),
          ),
          if (_busy) ...<Widget>[
            const SizedBox(height: 12),
            const LinearProgressIndicator(),
          ],
          if (_receiveError != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              _receiveError!,
              style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
            ),
          ],
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                'Приём открыт · ${_formatRemaining(_remaining)}',
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            TextButton.icon(
              onPressed: _stopReceiving,
              icon: const Icon(Icons.stop_circle_outlined),
              label: const Text('Остановить'),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Center(
          child: Container(
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
            ),
            child: QrImageView(
              data: session.qrPayload,
              version: QrVersions.auto,
              size: 190,
              backgroundColor: Colors.white,
            ),
          ),
        ),
        const SizedBox(height: 10),
        Center(
          child: SelectableText(
            session.pin,
            style: theme.textTheme.headlineMedium?.copyWith(
              fontWeight: FontWeight.w800,
              letterSpacing: 6,
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
            semanticsLabel: 'PIN ${session.pin}',
          ),
        ),
        Center(
          child: TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: session.pin));
              _snack('PIN скопирован');
            },
            icon: const Icon(Icons.copy_rounded, size: 18),
            label: const Text('Копировать PIN'),
          ),
        ),
        Text(
          'Отсканируйте QR-код на другом устройстве или введите PIN. '
          'Соединение шифруется одноразовым ключом (PBKDF2 + AES-256-GCM).',
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
        if (session.urls.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            session.urls.first,
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (session.mdnsError != null) ...<Widget>[
          const SizedBox(height: 6),
          Text(
            'mDNS недоступен: ${session.mdnsError}',
            textAlign: TextAlign.center,
            style: theme.textTheme.labelSmall?.copyWith(color: scheme.error),
          ),
        ],
        if (_receiveProgress != null) ...<Widget>[
          const SizedBox(height: 12),
          LinearProgressIndicator(value: _receiveProgress!.fraction),
          const SizedBox(height: 4),
          Text(
            'Приём: ${_receiveProgress!.name} · '
            '${formatBytes(_receiveProgress!.sentBytes)} из '
            '${formatBytes(_receiveProgress!.totalBytes)}',
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (_receiveError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _receiveError!,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        if (_receivedText.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Text('Полученный текст', style: theme.textTheme.titleSmall),
          const SizedBox(height: 4),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest,
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(_receivedText),
          ),
        ],
        if (_receivedFiles.isNotEmpty) ...<Widget>[
          const SizedBox(height: 12),
          Text(
            'Полученные файлы (${_receivedFiles.length})',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 4),
          for (final file in _receivedFiles)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.insert_drive_file_outlined),
              title: Text('${file['name'] ?? 'файл'}'),
              subtitle: Text(
                '${formatBytes((file['size'] as num?)?.toInt() ?? 0)}\n'
                '${file['path'] ?? ''}',
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildSendTab(ThemeData theme, ColorScheme scheme) {
    final hasTarget =
        _targetHost.isNotEmpty && _targetPort > 0 && _targetSid.isNotEmpty;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            OutlinedButton.icon(
              onPressed: _discovering ? null : _discover,
              icon: const Icon(Icons.radar_rounded),
              label: Text(_discovering ? 'Поиск…' : 'Найти рядом'),
            ),
            OutlinedButton.icon(
              onPressed: _scanQr,
              icon: const Icon(Icons.qr_code_scanner_rounded),
              label: const Text('Сканировать QR'),
            ),
          ],
        ),
        if (_receivers.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          for (final receiver in _receivers)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                receiver.sessionId == _targetSid
                    ? Icons.radio_button_checked_rounded
                    : Icons.radio_button_unchecked_rounded,
                color: receiver.sessionId == _targetSid
                    ? scheme.primary
                    : scheme.onSurfaceVariant,
              ),
              title: Text(receiver.name),
              subtitle: Text(
                '${receiver.platform} · ${receiver.host}:${receiver.port}',
              ),
              onTap: () => _selectReceiver(receiver),
            ),
        ],
        const SizedBox(height: 8),
        TextField(
          controller: _codeController,
          decoration: InputDecoration(
            labelText: context.tr('Код или ссылка из QR'),
            prefixIcon: const Icon(Icons.qr_code_2_rounded),
            suffixIcon: IconButton(
              tooltip: context.tr('Заполнить из кода'),
              onPressed: _applyCode,
              icon: const Icon(Icons.check_rounded),
            ),
          ),
          autocorrect: false,
          maxLines: 2,
          minLines: 1,
        ),
        const SizedBox(height: 8),
        Row(
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: _pinController,
                keyboardType: TextInputType.number,
                maxLength: 8,
                inputFormatters: <TextInputFormatter>[
                  FilteringTextInputFormatter.digitsOnly,
                ],
                decoration: InputDecoration(
                  labelText: context.tr('PIN из 6 цифр'),
                  prefixIcon: const Icon(Icons.pin_rounded),
                  counterText: '',
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              flex: 2,
              child: Text(
                hasTarget
                    ? 'Цель: $_targetHost:$_targetPort'
                    : 'Выберите устройство выше или отсканируйте QR',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: hasTarget ? scheme.primary : scheme.onSurfaceVariant,
                  fontWeight: hasTarget ? FontWeight.w600 : null,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _sendFiles.isEmpty
                    ? 'Файлы не выбраны'
                    : 'Выбрано файлов: ${_sendFiles.length}',
                style: theme.textTheme.bodySmall,
              ),
            ),
            TextButton.icon(
              onPressed: _sending ? null : _pickFiles,
              icon: const Icon(Icons.attach_file_rounded, size: 18),
              label: const Text('Выбрать файлы'),
            ),
          ],
        ),
        if (_sendFiles.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 120),
            child: ListView(
              shrinkWrap: true,
              children: <Widget>[
                for (final path in _sendFiles)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.insert_drive_file_outlined),
                    title: Text(
                      path.split(RegExp(r'[/\\]')).last,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text(path, overflow: TextOverflow.ellipsis),
                    trailing: IconButton(
                      tooltip: context.tr('Убрать'),
                      onPressed: _sending
                          ? null
                          : () => setState(() => _sendFiles.remove(path)),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ),
              ],
            ),
          ),
        const SizedBox(height: 6),
        TextField(
          controller: _textController,
          decoration: InputDecoration(
            labelText: context.tr('Текст или ссылка'),
            prefixIcon: const Icon(Icons.notes_rounded),
          ),
          minLines: 2,
          maxLines: 4,
          enabled: !_sending,
        ),
        if (_sendProgress != null) ...<Widget>[
          const SizedBox(height: 10),
          LinearProgressIndicator(value: _sendProgress!.fraction),
          const SizedBox(height: 4),
          Text(
            'Отправка: ${_sendProgress!.name} · '
            '${formatBytes(_sendProgress!.sentBytes)} из '
            '${formatBytes(_sendProgress!.totalBytes)}',
            style: theme.textTheme.bodySmall,
          ),
        ],
        if (_sendError != null) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            _sendError!,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
        ],
        const SizedBox(height: 12),
        FilledButton.icon(
          onPressed: _sending ? null : _send,
          icon: _sending
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.send_rounded),
          label: Text(_sending ? 'Отправка…' : 'Отправить'),
        ),
        const SizedBox(height: 6),
        Text(
          'Файлы сохраняются в папку «Загрузки/LAN Sync QuickShare». '
          'PIN и ключ сессии уничтожаются после закрытия.',
          style: theme.textTheme.labelSmall?.copyWith(
            color: scheme.onSurfaceVariant,
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final width = (MediaQuery.sizeOf(context).width - 48)
        .clamp(320.0, 600.0)
        .toDouble();
    final maxHeight = MediaQuery.sizeOf(context).height * 0.82;
    return AlertDialog(
      icon: const Icon(Icons.send_rounded),
      title: const Text('Быстрая отправка без сопряжения'),
      content: SizedBox(
        width: width,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                SegmentedButton<int>(
                  segments: const <ButtonSegment<int>>[
                    ButtonSegment<int>(
                      value: 0,
                      icon: Icon(Icons.download_rounded),
                      label: Text('Принять'),
                    ),
                    ButtonSegment<int>(
                      value: 1,
                      icon: Icon(Icons.upload_rounded),
                      label: Text('Отправить'),
                    ),
                  ],
                  selected: <int>{_mode},
                  onSelectionChanged: (selection) {
                    if (selection.isEmpty) {
                      return;
                    }
                    setState(() => _mode = selection.first);
                  },
                ),
                const SizedBox(height: 14),
                if (_mode == 0)
                  _buildReceiveTab(theme, scheme)
                else
                  _buildSendTab(theme, scheme),
              ],
            ),
          ),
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
}

class _QuickQrScanDialog extends StatefulWidget {
  const _QuickQrScanDialog();

  @override
  State<_QuickQrScanDialog> createState() => _QuickQrScanDialogState();
}

class _QuickQrScanDialogState extends State<_QuickQrScanDialog> {
  bool _handled = false;
  String? _error;

  void _onDetect(BarcodeCapture capture) {
    if (_handled || !mounted) {
      return;
    }
    try {
      for (final barcode in capture.barcodes) {
        final raw = barcode.rawValue;
        if (raw != null && raw.trim().isNotEmpty) {
          _handled = true;
          Navigator.of(context).pop(raw);
          return;
        }
      }
    } catch (error) {
      if (mounted) {
        setState(() => _error = 'Не удалось распознать QR-код: $error');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return AlertDialog(
      icon: const Icon(Icons.qr_code_scanner_rounded),
      title: const Text('Сканировать QR-код LAN Sync'),
      content: SizedBox(
        width: 300,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Text(
              'Наведите камеру на QR-код приёмника',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: SizedBox(
                width: 300,
                height: 320,
                child: Builder(
                  builder: (context) {
                    try {
                      return MobileScanner(
                        onDetect: _onDetect,
                        errorBuilder: (context, error) => Center(
                          child: Padding(
                            padding: const EdgeInsets.all(16),
                            child: Text(
                              'Не удалось открыть камеру. Проверьте разрешение.',
                              textAlign: TextAlign.center,
                              style: TextStyle(color: scheme.error),
                            ),
                          ),
                        ),
                      );
                    } catch (error) {
                      return Center(
                        child: Padding(
                          padding: const EdgeInsets.all(16),
                          child: Text(
                            'Сканер QR недоступен: $error',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: scheme.error),
                          ),
                        ),
                      );
                    }
                  },
                ),
              ),
            ),
            if (_error != null) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
              ),
            ],
          ],
        ),
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Отмена'),
        ),
      ],
    );
  }
}
