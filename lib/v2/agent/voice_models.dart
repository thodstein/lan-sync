/// Модели голосового AI-помощника и управления экраном (Этап 7).
library;

import 'dart:convert';
import 'dart:typed_data';

/// Состояния голосового контура (Push-to-Talk state machine).
enum VoiceAgentState { idle, listening, recognizing, thinking, speaking, error }

/// Источник голосовой команды.
enum PttOrigin { desktopHotkey, androidButton, wakeWord, remoteControl }

/// Конфигурация голосового агента и экранного зрения.
class VoiceAgentConfig {
  const VoiceAgentConfig({
    this.pttMaxDuration = const Duration(seconds: 30),
    this.minPttDuration = const Duration(milliseconds: 120),
    this.sttTimeout = const Duration(seconds: 8),
    this.ttsTimeout = const Duration(seconds: 6),
    this.confirmationTimeout = const Duration(seconds: 20),
    this.vlmTimeout = const Duration(seconds: 15),
    this.screenCaptureTimeout = const Duration(seconds: 2),
    this.historyLimit = 50,
    this.maxCommandLength = 1000,
    this.maxActionsPerPlan = 12,
    this.setOfMarkRows = 8,
    this.setOfMarkCols = 12,
    this.preferLocalVlm = false,
    this.ttsMaxChars = 600,
    this.actionStepDelay = const Duration(milliseconds: 120),
    this.remoteMaxCommandsPerMinute = 12,
  });

  final Duration pttMaxDuration;
  final Duration minPttDuration;
  final Duration sttTimeout;
  final Duration ttsTimeout;
  final Duration confirmationTimeout;
  final Duration vlmTimeout;
  final Duration screenCaptureTimeout;
  final int historyLimit;
  final int maxCommandLength;
  final int maxActionsPerPlan;
  final int setOfMarkRows;
  final int setOfMarkCols;
  final bool preferLocalVlm;
  final int ttsMaxChars;
  final Duration actionStepDelay;
  final int remoteMaxCommandsPerMinute;
}

/// Запрос распознавания речи.
class SttRequest {
  const SttRequest({
    required this.audioBytes,
    this.mimeType = 'audio/wav',
    this.sampleRate = 16000,
    this.language = 'ru-RU',
    this.prompt,
    this.timeout,
  });

  final Uint8List audioBytes;
  final String mimeType;
  final int sampleRate;
  final String language;
  final String? prompt;
  final Duration? timeout;
}

/// Результат распознавания речи.
class SttResult {
  const SttResult({
    required this.text,
    required this.engine,
    required this.offline,
    required this.latencyMs,
    this.confidence,
  });

  final String text;
  final String engine;
  final bool offline;
  final int latencyMs;
  final double? confidence;
}

/// Параметры синтеза речи.
class TtsOptions {
  const TtsOptions({
    this.voice = 'ru_RU-irina-medium',
    this.rate = 1.0,
    this.pitch = 0.0,
    this.maxChars = 600,
    this.timeout = const Duration(seconds: 6),
  });

  final String voice;
  final double rate;
  final double pitch;
  final int maxChars;
  final Duration timeout;
}

/// Результат синтеза/озвучивания.
class TtsResult {
  const TtsResult({
    required this.text,
    required this.engine,
    required this.latencyMs,
    required this.spoken,
    this.cancelled = false,
    this.audioBytes,
  });

  final String text;
  final String engine;
  final int latencyMs;
  final bool spoken;
  final bool cancelled;
  final Uint8List? audioBytes;
}

/// Точка в глобальных логических координатах рабочего стола.
class ScreenPoint {
  const ScreenPoint(this.x, this.y);

  final double x;
  final double y;

  @override
  String toString() => 'ScreenPoint($x, $y)';

  @override
  bool operator ==(Object other) =>
      other is ScreenPoint && other.x == x && other.y == y;

  @override
  int get hashCode => Object.hash(x, y);
}

/// Прямоугольник в глобальных логических координатах.
class ScreenRect {
  const ScreenRect({
    required this.left,
    required this.top,
    required this.width,
    required this.height,
  });

  final double left;
  final double top;
  final double width;
  final double height;

  double get right => left + width;
  double get bottom => top + height;
  ScreenPoint get center => ScreenPoint(left + width / 2, top + height / 2);
  bool get isEmpty => width <= 0 || height <= 0;

  bool contains(ScreenPoint point, {double tolerance = 0}) {
    return point.x >= left - tolerance &&
        point.x <= right + tolerance &&
        point.y >= top - tolerance &&
        point.y <= bottom + tolerance;
  }

  bool intersects(ScreenRect other) {
    return left < other.right &&
        right > other.left &&
        top < other.bottom &&
        bottom > other.top;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'left': left,
    'top': top,
    'width': width,
    'height': height,
  };

  static ScreenRect fromJson(Map<String, dynamic> json) {
    return ScreenRect(
      left: _asDouble(json['left']),
      top: _asDouble(json['top']),
      width: _asDouble(json['width']),
      height: _asDouble(json['height']),
    );
  }

  @override
  String toString() => 'ScreenRect($left,$top,${width}x$height)';
}

/// Информация о мониторе (мультимониторы и DPI).
class MonitorInfo {
  const MonitorInfo({
    required this.id,
    required this.name,
    required this.bounds,
    this.scaleFactor = 1.0,
    this.isPrimary = false,
  });

  final String id;
  final String name;

  /// Логические координаты монитора на виртуальном рабочем столе.
  final ScreenRect bounds;

  /// Масштаб DPI (1.0 = 100%, 1.5 = 150%).
  final double scaleFactor;
  final bool isPrimary;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'bounds': bounds.toJson(),
    'scaleFactor': scaleFactor,
    'isPrimary': isPrimary,
  };

  static MonitorInfo fromJson(Map<String, dynamic> json) {
    final rawBounds = json['bounds'];
    return MonitorInfo(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? ''}',
      bounds: rawBounds is Map
          ? ScreenRect.fromJson(Map<String, dynamic>.from(rawBounds))
          : const ScreenRect(left: 0, top: 0, width: 1920, height: 1080),
      scaleFactor: _asDouble(json['scaleFactor'], fallback: 1.0),
      isPrimary: json['isPrimary'] == true,
    );
  }
}

/// Кадр экрана, полученный адаптером захвата (xcap/DXGI или fake).
class CapturedFrame {
  const CapturedFrame({
    required this.monitorId,
    required this.imageBytes,
    required this.width,
    required this.height,
    required this.screenRect,
    required this.scaleFactor,
    required this.capturedAt,
    this.latencyMs = 0,
    this.mimeType = 'image/png',
  });

  final String monitorId;

  /// Закодированное изображение (PNG/JPEG/WebP) либо сырой RGBA.
  final Uint8List imageBytes;
  final int width;
  final int height;

  /// Логические координаты монитора для преобразования пикселей кадра.
  final ScreenRect screenRect;
  final double scaleFactor;
  final DateTime capturedAt;
  final int latencyMs;
  final String mimeType;

  /// Преобразует пиксель изображения в глобальные координаты экрана.
  ScreenPoint imagePixelToGlobal(double px, double py) {
    final scaleX = width <= 0 ? 1.0 : width / screenRect.width;
    final scaleY = height <= 0 ? 1.0 : height / screenRect.height;
    return ScreenPoint(
      screenRect.left + px / scaleX,
      screenRect.top + py / scaleY,
    );
  }

  /// Преобразует глобальную точку в пиксель изображения.
  ScreenPoint globalToImagePixel(double gx, double gy) {
    final scaleX = width <= 0 ? 1.0 : width / screenRect.width;
    final scaleY = height <= 0 ? 1.0 : height / screenRect.height;
    return ScreenPoint(
      (gx - screenRect.left) * scaleX,
      (gy - screenRect.top) * scaleY,
    );
  }

  CapturedFrame copyWith({
    Uint8List? imageBytes,
    String? mimeType,
    int? latencyMs,
    DateTime? capturedAt,
  }) {
    return CapturedFrame(
      monitorId: monitorId,
      imageBytes: imageBytes ?? this.imageBytes,
      width: width,
      height: height,
      screenRect: screenRect,
      scaleFactor: scaleFactor,
      capturedAt: capturedAt ?? this.capturedAt,
      latencyMs: latencyMs ?? this.latencyMs,
      mimeType: mimeType ?? this.mimeType,
    );
  }
}

/// Узел дерева UIA (uiautomation-rs) или иерархии Android.
class UiNode {
  const UiNode({
    required this.id,
    required this.name,
    required this.controlType,
    required this.bounds,
    this.automationId = '',
    this.windowTitle = '',
    this.monitorId = '',
    this.enabled = true,
    this.isPasswordField = false,
  });

  final String id;
  final String name;
  final String controlType;
  final ScreenRect bounds;
  final String automationId;
  final String windowTitle;
  final String monitorId;
  final bool enabled;
  final bool isPasswordField;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'name': name,
    'controlType': controlType,
    'bounds': bounds.toJson(),
    'automationId': automationId,
    'windowTitle': windowTitle,
    'monitorId': monitorId,
    'enabled': enabled,
    'isPasswordField': isPasswordField,
  };

  static UiNode fromJson(Map<String, dynamic> json) {
    final rawBounds = json['bounds'];
    return UiNode(
      id: '${json['id'] ?? ''}',
      name: '${json['name'] ?? ''}',
      controlType: '${json['controlType'] ?? ''}',
      bounds: rawBounds is Map
          ? ScreenRect.fromJson(Map<String, dynamic>.from(rawBounds))
          : const ScreenRect(left: 0, top: 0, width: 0, height: 0),
      automationId: '${json['automationId'] ?? ''}',
      windowTitle: '${json['windowTitle'] ?? ''}',
      monitorId: '${json['monitorId'] ?? ''}',
      enabled: json['enabled'] != false,
      isPasswordField: json['isPasswordField'] == true,
    );
  }
}

/// Set-of-Mark метка на скриншоте (элемент UIA или ячейка сетки).
class SetOfMark {
  const SetOfMark({
    required this.index,
    required this.label,
    required this.globalRect,
    required this.imageRect,
    this.uiNodeId,
    this.name,
    this.controlType,
    this.isGridCell = false,
  });

  final int index;
  final String label;
  final ScreenRect globalRect;
  final ScreenRect imageRect;
  final String? uiNodeId;
  final String? name;
  final String? controlType;
  final bool isGridCell;

  ScreenPoint get globalCenter => globalRect.center;
  ScreenPoint get imageCenter => imageRect.center;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'index': index,
    'label': label,
    'globalRect': globalRect.toJson(),
    'imageRect': imageRect.toJson(),
    'uiNodeId': uiNodeId,
    'name': name,
    'controlType': controlType,
    'isGridCell': isGridCell,
  };
}

/// Результат Set-of-Mark разметки кадра.
class SetOfMarkResult {
  const SetOfMarkResult({
    required this.frame,
    required this.marks,
    required this.rows,
    required this.cols,
  });

  final CapturedFrame frame;
  final List<SetOfMark> marks;
  final int rows;
  final int cols;

  SetOfMark? byLabel(String label) {
    final normalized = label.trim().toLowerCase();
    for (final mark in marks) {
      if (mark.label.toLowerCase() == normalized ||
          mark.index.toString() == normalized) {
        return mark;
      }
    }
    return null;
  }

  SetOfMark? byIndex(int index) {
    for (final mark in marks) {
      if (mark.index == index) {
        return mark;
      }
    }
    return null;
  }

  /// Текст промпта для VLM с перечислением меток (Set-of-Mark).
  String toPrompt({
    required String command,
    List<UiNode> visibleNodes = const <UiNode>[],
  }) {
    final buffer = StringBuffer();
    buffer
      ..writeln('Ты — помощник управления компьютером. Отвечай строго JSON.')
      ..writeln('Команда пользователя: $command')
      ..writeln(
        'На изображении нанесены пронумерованные метки. Используй только '
        'метки из списка ниже.',
      );
    for (final mark in marks) {
      final cx = mark.imageCenter.x.toStringAsFixed(1);
      final cy = mark.imageCenter.y.toStringAsFixed(1);
      final name = mark.name?.trim() ?? '';
      final kind = mark.controlType?.trim() ?? '';
      final details = <String>[
        if (name.isNotEmpty) 'name="$name"',
        if (kind.isNotEmpty) 'type=$kind',
        if (mark.isGridCell) 'grid',
      ].join(' ');
      buffer.writeln(
        '- метка ${mark.label} (#${mark.index}) центр=($cx,$cy) $details',
      );
    }
    if (visibleNodes.isNotEmpty) {
      buffer.writeln('Элементы UIA (не более 40):');
      for (final node in visibleNodes.take(40)) {
        final name = node.name.trim();
        if (name.isEmpty) {
          continue;
        }
        buffer.writeln(
          '- id=${node.automationId.isEmpty ? node.id : node.automationId} '
          'name="$name" control=${node.controlType}',
        );
      }
    }
    buffer.writeln(
      'Формат ответа: {"summary":"...","actions":[{"type":"click",'
      '"mark":1}]}. Допустимые type: click, doubleClick, rightClick, '
      'typeText, pressHotkey, scroll, launchProgram, focusWindow, '
      'systemCommand, wait, finish.',
    );
    return buffer.toString();
  }
}

/// Запрос к VLM (облачному или локальному).
class VlmRequest {
  const VlmRequest({
    required this.prompt,
    required this.frame,
    required this.marks,
    required this.cloudAllowed,
    required this.localOnly,
    this.timeout = const Duration(seconds: 15),
    this.maxOutputTokens = 512,
  });

  final String prompt;
  final CapturedFrame frame;
  final SetOfMarkResult marks;
  final bool cloudAllowed;
  final bool localOnly;
  final Duration timeout;
  final int maxOutputTokens;
}

/// Ответ VLM.
class VlmResponse {
  const VlmResponse({
    required this.text,
    required this.model,
    required this.local,
    required this.latencyMs,
  });

  final String text;
  final String model;
  final bool local;
  final int latencyMs;
}

/// Действие, которое агент должен выполнить через enigo/системный исполнитель.
enum AgentActionType {
  click,
  doubleClick,
  rightClick,
  moveMouse,
  typeText,
  pressHotkey,
  scroll,
  launchProgram,
  focusWindow,
  systemCommand,
  wait,
  finish,
}

/// Запланированное действие.
class AgentAction {
  const AgentAction({
    required this.type,
    this.x,
    this.y,
    this.markIndex,
    this.uiNodeId,
    this.text,
    this.keys = const <String>[],
    this.scrollDx = 0,
    this.scrollDy = 0,
    this.program,
    this.arguments = const <String>[],
    this.windowTitle,
    this.systemCommand,
    this.waitMs = 0,
    this.comment,
  });

  final AgentActionType type;
  final double? x;
  final double? y;
  final int? markIndex;
  final String? uiNodeId;
  final String? text;
  final List<String> keys;
  final double scrollDx;
  final double scrollDy;
  final String? program;
  final List<String> arguments;
  final String? windowTitle;
  final String? systemCommand;
  final int waitMs;
  final String? comment;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'type': type.name,
    if (x != null) 'x': x,
    if (y != null) 'y': y,
    if (markIndex != null) 'markIndex': markIndex,
    if (uiNodeId != null) 'uiNodeId': uiNodeId,
    if (text != null) 'text': text,
    if (keys.isNotEmpty) 'keys': keys,
    if (scrollDx != 0) 'scrollDx': scrollDx,
    if (scrollDy != 0) 'scrollDy': scrollDy,
    if (program != null) 'program': program,
    if (arguments.isNotEmpty) 'arguments': arguments,
    if (windowTitle != null) 'windowTitle': windowTitle,
    if (systemCommand != null) 'systemCommand': systemCommand,
    if (waitMs > 0) 'waitMs': waitMs,
    if (comment != null) 'comment': comment,
  };
}

/// План действий, построенный из ответа VLM.
class AgentPlan {
  const AgentPlan({
    required this.summary,
    required this.actions,
    required this.rawResponse,
    required this.usedLocalModel,
    this.model,
  });

  final String summary;
  final List<AgentAction> actions;
  final String rawResponse;
  final bool usedLocalModel;
  final String? model;
}

/// Класс опасного действия, требующий подтверждения.
enum DangerKind { deletion, sending, passwordAccess, payment, adminCommand }

/// Результат классификатора опасных действий.
class DangerAssessment {
  const DangerAssessment({required this.kinds, required this.reasons});

  const DangerAssessment.safe()
    : kinds = const <DangerKind>{},
      reasons = const <String>[];

  final Set<DangerKind> kinds;
  final List<String> reasons;

  bool get isDangerous => kinds.isNotEmpty;

  String get summary {
    if (kinds.isEmpty) {
      return 'Безопасное действие';
    }
    final labels = kinds
        .map((kind) {
          switch (kind) {
            case DangerKind.deletion:
              return 'удаление';
            case DangerKind.sending:
              return 'отправка';
            case DangerKind.passwordAccess:
              return 'пароли';
            case DangerKind.payment:
              return 'оплата';
            case DangerKind.adminCommand:
              return 'админ-команда';
          }
        })
        .join(', ');
    return 'Требуется подтверждение: $labels';
  }
}

/// Запрос подтверждения опасного действия (голос + окно).
class ConfirmationRequest {
  const ConfirmationRequest({
    required this.id,
    required this.command,
    required this.assessment,
    required this.createdAt,
    required this.timeout,
    this.planSummary,
  });

  final String id;
  final String command;
  final DangerAssessment assessment;
  final DateTime createdAt;
  final Duration timeout;
  final String? planSummary;
}

/// Решение пользователя по опасному действию.
class ConfirmationDecision {
  const ConfirmationDecision({
    required this.approved,
    required this.byVoice,
    required this.byWindow,
    required this.reason,
    this.timedOut = false,
  });

  const ConfirmationDecision.denied({
    String reason = 'Действие отклонено',
    bool timedOut = false,
  }) : approved = false,
       byVoice = false,
       byWindow = false,
       reason = reason,
       timedOut = timedOut;

  final bool approved;
  final bool byVoice;
  final bool byWindow;
  final String reason;
  final bool timedOut;

  /// Подтверждение засчитывается только при обоих согласиях.
  static ConfirmationDecision evaluate({
    required bool? voice,
    required bool? window,
    String? denyReason,
  }) {
    final approved = voice == true && window == true;
    return ConfirmationDecision(
      approved: approved,
      byVoice: voice == true,
      byWindow: window == true,
      reason: approved
          ? 'Подтверждено голосом и окном'
          : (denyReason ?? 'Нет подтверждения голосом и окном'),
    );
  }
}

/// Запись шага выполнения сценария.
class AgentStepRecord {
  const AgentStepRecord({
    required this.action,
    required this.success,
    required this.message,
    required this.elapsedMs,
  });

  final AgentAction action;
  final bool success;
  final String message;
  final int elapsedMs;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'action': action.toJson(),
    'success': success,
    'message': message,
    'elapsedMs': elapsedMs,
  };
}

/// Итоговый отчёт голосового агента.
class AgentReport {
  const AgentReport({
    required this.commandId,
    required this.command,
    required this.success,
    required this.state,
    required this.message,
    required this.startedAt,
    required this.finishedAt,
    this.actions = const <AgentStepRecord>[],
    this.killSwitchTriggered = false,
    this.confirmationDenied = false,
    this.usedLocalVlm = false,
    this.vlmModel,
    this.planSummary,
    this.screenshotBase64,
    this.error,
  });

  final String commandId;
  final String command;
  final bool success;
  final VoiceAgentState state;
  final String message;
  final DateTime startedAt;
  final DateTime finishedAt;
  final List<AgentStepRecord> actions;
  final bool killSwitchTriggered;
  final bool confirmationDenied;
  final bool usedLocalVlm;
  final String? vlmModel;
  final String? planSummary;
  final String? screenshotBase64;
  final String? error;

  int get durationMs => finishedAt.difference(startedAt).inMilliseconds;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'commandId': commandId,
    'command': command,
    'success': success,
    'state': state.name,
    'message': message,
    'startedAt': startedAt.toUtc().millisecondsSinceEpoch,
    'finishedAt': finishedAt.toUtc().millisecondsSinceEpoch,
    'actions': actions.map((step) => step.toJson()).toList(growable: false),
    'killSwitchTriggered': killSwitchTriggered,
    'confirmationDenied': confirmationDenied,
    'usedLocalVlm': usedLocalVlm,
    'vlmModel': vlmModel,
    'planSummary': planSummary,
    'screenshotBase64': screenshotBase64,
    'error': error,
  };
}

/// Запись истории голосовых команд (без секретов).
class VoiceCommandRecord {
  const VoiceCommandRecord({
    required this.id,
    required this.redactedText,
    required this.origin,
    required this.at,
    required this.dangerous,
    required this.success,
  });

  final String id;
  final String redactedText;
  final PttOrigin origin;
  final DateTime at;
  final bool dangerous;
  final bool success;
}

/// Событие удалённого управления (подписанный конверт).
class RemoteControlEnvelope {
  const RemoteControlEnvelope({
    required this.id,
    required this.deviceId,
    required this.seq,
    required this.nonce,
    required this.timestampMs,
    required this.command,
    required this.signatureBase64,
  });

  final String id;
  final String deviceId;
  final int seq;
  final String nonce;
  final int timestampMs;
  final String command;
  final String signatureBase64;

  /// Каноническая строка для подписи Ed25519.
  String signingPayload() {
    return '$id|$deviceId|$seq|$nonce|$timestampMs|$command';
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    'id': id,
    'deviceId': deviceId,
    'seq': seq,
    'nonce': nonce,
    'timestampMs': timestampMs,
    'command': command,
    'signature': signatureBase64,
  };

  static RemoteControlEnvelope? tryParse(Map<String, dynamic> json) {
    final id = '${json['id'] ?? ''}'.trim();
    final deviceId = '${json['deviceId'] ?? ''}'.trim();
    final nonce = '${json['nonce'] ?? ''}'.trim();
    final command = '${json['command'] ?? ''}'.trim();
    final signature = '${json['signature'] ?? ''}'.trim();
    final seq = (json['seq'] as num?)?.toInt();
    final timestampMs = (json['timestampMs'] as num?)?.toInt();
    if (id.isEmpty ||
        deviceId.isEmpty ||
        nonce.isEmpty ||
        command.isEmpty ||
        signature.isEmpty ||
        seq == null ||
        timestampMs == null) {
      return null;
    }
    return RemoteControlEnvelope(
      id: id,
      deviceId: deviceId,
      seq: seq,
      nonce: nonce,
      timestampMs: timestampMs,
      command: command,
      signatureBase64: signature,
    );
  }
}

/// Результат обработки удалённой команды.
class RemoteControlResult {
  const RemoteControlResult({
    required this.ok,
    required this.status,
    this.report,
    this.screenshotBase64,
    this.error,
  });

  final bool ok;
  final String status;
  final AgentReport? report;
  final String? screenshotBase64;
  final String? error;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'ok': ok,
    'status': status,
    if (report != null) 'report': report!.toJson(),
    if (screenshotBase64 != null) 'screenshot': screenshotBase64,
    if (error != null) 'error': error,
  };
}

/// Редактирование секретов перед записью в историю/логи.
String redactVoiceText(String text) {
  var result = text.replaceAll(RegExp(r'\s+'), ' ').trim();
  // Блоки приватных ключей.
  result = result.replaceAll(
    RegExp(
      r'-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?-----END [A-Z ]*PRIVATE KEY-----',
      caseSensitive: false,
    ),
    '[PRIVATE_KEY]',
  );
  // Пароли/токены/секреты по ключевому слову.
  result = result.replaceAllMapped(
    RegExp(
      r'(password|passwd|пароль|пароли|passcode|pin|пин|token|токен|secret|секрет|api[_ -]?key|seed phrase|recovery key)\s*[:=]?\s*([^\s,;]+)',
      caseSensitive: false,
    ),
    (match) => '${match.group(1)}: [REDACTED]',
  );
  // Номера банковских карт (13–19 цифр с пробелами/дефисами).
  result = result.replaceAllMapped(
    RegExp(r'(^|[^\d])((?:\d[ -]?){12,18}\d)(?![\d])'),
    (match) {
      final prefix = match.group(1) ?? '';
      final raw = match.group(2) ?? '';
      final digits = raw.replaceAll(RegExp(r'[^0-9]'), '');
      if (digits.length >= 13 && digits.length <= 19) {
        return '$prefix[CARD]';
      }
      return '$prefix$raw';
    },
  );
  // Длинные токены/ключи (hex/base64).
  result = result.replaceAllMapped(
    RegExp(r'(^|[^A-Za-z0-9+/=_-])([A-Za-z0-9+/=_-]{24,})(?![A-Za-z0-9+/=_-])'),
    (match) {
      final prefix = match.group(1) ?? '';
      final value = match.group(2) ?? '';
      final hasDigit = value.contains(RegExp(r'\d'));
      final hasLetter = value.contains(RegExp(r'[A-Za-z]'));
      if (hasDigit && hasLetter) {
        return '$prefix[TOKEN]';
      }
      return '$prefix$value';
    },
  );
  return result;
}

/// Безопасный JSON-разбор ответа VLM (снимает markdown-обёртки).
Map<String, dynamic>? parseVlmJsonObject(String raw) {
  var text = raw.trim();
  if (text.startsWith('```')) {
    final firstNewline = text.indexOf('\n');
    if (firstNewline >= 0) {
      text = text.substring(firstNewline + 1);
    }
    final closing = text.lastIndexOf('```');
    if (closing >= 0) {
      text = text.substring(0, closing);
    }
    text = text.trim();
  }
  final start = text.indexOf('{');
  final end = text.lastIndexOf('}');
  if (start < 0 || end <= start) {
    return null;
  }
  final candidate = text.substring(start, end + 1);
  try {
    final decoded = jsonDecode(candidate);
    if (decoded is Map) {
      return Map<String, dynamic>.from(decoded);
    }
  } catch (_) {
    // Некорректный JSON.
  }
  return null;
}

double _asDouble(dynamic value, {double fallback = 0}) {
  if (value is num) {
    return value.toDouble();
  }
  if (value is String) {
    return double.tryParse(value.trim()) ?? fallback;
  }
  return fallback;
}
