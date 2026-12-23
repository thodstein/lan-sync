/// Разбор внешних действий запуска LAN Sync: ссылок `lansync://` (Windows
/// protocol handler, Jump List, действия toast-уведомлений) и строковых
/// действий Android (плитки быстрых настроек, App Shortcuts, виджет).
///
/// Парсер намеренно строгий: принимает только известные команды и вкладки,
/// ограничивает длину входа и текста, не выполняет никаких побочных действий
/// и не бросает исключений на некорректных данных.
library;

/// Вид внешнего действия.
enum DeepLinkKind {
  /// Открыть вкладку приложения (по умолчанию — дашборд).
  openTab,

  /// Открыть карточку LAN Clipboard на дашборде.
  clipboard,

  /// Открыть диалог быстрой отправки без сопряжения.
  quickShare,

  /// Открыть диалог фото-бэкапа Android → ПК.
  photoBackup,

  /// Запустить синхронизацию сейчас.
  syncNow,

  /// Переключить паузу синхронизации.
  togglePause,

  /// Заблокировать приложение.
  lock,

  /// Отправить текст через LAN Clipboard.
  sendText,

  /// Открыть командную палитру (поиск и действия).
  search,

  /// Некорректная или неизвестная ссылка/действие.
  unknown,
}

/// Разобранное действие запуска.
class DeepLinkAction {
  const DeepLinkAction({required this.kind, this.tab, this.text});

  const DeepLinkAction.unknown() : this(kind: DeepLinkKind.unknown);

  final DeepLinkKind kind;

  /// Имя вкладки (`dashboard`, `categories`, `vault`, `chat`, `devices`,
  /// `logs`) для [DeepLinkKind.openTab].
  final String? tab;

  /// Текст для [DeepLinkKind.sendText].
  final String? text;

  bool get isKnown => kind != DeepLinkKind.unknown;
}

/// Максимальная длина входной ссылки/действия (защита от злоупотреблений).
const int maxDeepLinkLength = 8192;

/// Максимальная длина текста для `lansync://send?text=...`.
const int maxDeepLinkTextLength = 4096;

const Set<String> deepLinkTabs = <String>{
  'dashboard',
  'categories',
  'vault',
  'chat',
  'devices',
  'logs',
};

const Map<String, String> _tabAliases = <String, String>{
  'dashboard': 'dashboard',
  'home': 'dashboard',
  'categories': 'categories',
  'folders': 'categories',
  'vault': 'vault',
  'passwords': 'vault',
  'chat': 'chat',
  'devices': 'devices',
  'security': 'devices',
  'settings': 'devices',
  'logs': 'logs',
  'journal': 'logs',
};

/// Разбирает строковое действие Android/legacy (`clipboard`, `quick_share`,
/// `photo_backup`, `sync`, `chat`, `vault`, `devices`, `toggle_pause`,
/// `search`) или ссылку `lansync://...`.
DeepLinkAction parseLaunchAction(String? raw) {
  if (raw == null) {
    return const DeepLinkAction.unknown();
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > maxDeepLinkLength) {
    return const DeepLinkAction.unknown();
  }
  final lower = trimmed.toLowerCase();
  if (lower.startsWith('lansync:') || lower.startsWith('lansync%3a')) {
    return parseDeepLink(trimmed);
  }
  switch (lower) {
    case 'clipboard':
      return const DeepLinkAction(kind: DeepLinkKind.clipboard);
    case 'quick_share':
    case 'quick-share':
    case 'quickshare':
      return const DeepLinkAction(kind: DeepLinkKind.quickShare);
    case 'photo_backup':
    case 'photo-backup':
    case 'photo':
      return const DeepLinkAction(kind: DeepLinkKind.photoBackup);
    case 'sync':
      return const DeepLinkAction(kind: DeepLinkKind.syncNow);
    case 'toggle_pause':
    case 'toggle-pause':
    case 'pause':
      return const DeepLinkAction(kind: DeepLinkKind.togglePause);
    case 'lock':
      return const DeepLinkAction(kind: DeepLinkKind.lock);
    case 'search':
      return const DeepLinkAction(kind: DeepLinkKind.search);
    case 'dashboard':
    case 'categories':
    case 'vault':
    case 'chat':
    case 'devices':
    case 'logs':
      return DeepLinkAction(kind: DeepLinkKind.openTab, tab: lower);
    default:
      return const DeepLinkAction.unknown();
  }
}

final RegExp _controlChars = RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');

/// Разбирает ссылку `lansync://<команда>[/<параметр>][?text=...]`.
///
/// Поддерживаются:
///  * `lansync://open[/<вкладка>]` и `lansync://open?tab=<вкладка>`;
///  * `lansync://clipboard`, `lansync://quick-share`, `lansync://photo-backup`;
///  * `lansync://sync`, `lansync://pause`, `lansync://lock`, `lansync://search`;
///  * `lansync://send?text=<до 4096 символов>`;
///  * `lansync://dashboard|chat|vault|devices|categories|logs` (сокращения).
DeepLinkAction parseDeepLink(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty || trimmed.length > maxDeepLinkLength) {
    return const DeepLinkAction.unknown();
  }
  if (_controlChars.hasMatch(trimmed)) {
    return const DeepLinkAction.unknown();
  }
  Uri uri;
  try {
    uri = Uri.parse(trimmed);
  } on FormatException {
    return const DeepLinkAction.unknown();
  }
  if (uri.scheme.toLowerCase() != 'lansync') {
    return const DeepLinkAction.unknown();
  }
  if (!uri.hasAuthority) {
    // Допускаем форму `lansync:open/chat` без `//`.
    final colon = trimmed.indexOf(':');
    if (colon < 0) {
      return const DeepLinkAction.unknown();
    }
    final rest = trimmed.substring(colon + 1).replaceFirst(RegExp(r'^/+'), '');
    try {
      uri = Uri.parse('lansync://$rest');
    } on FormatException {
      return const DeepLinkAction.unknown();
    }
  }
  if (uri.scheme.toLowerCase() != 'lansync' ||
      uri.userInfo.isNotEmpty ||
      uri.port != 0) {
    return const DeepLinkAction.unknown();
  }
  final String host;
  final List<String> segments;
  final Map<String, String> params;
  try {
    host = uri.host.toLowerCase();
    segments = uri.pathSegments
        .map((segment) => segment.trim().toLowerCase())
        .where((segment) => segment.isNotEmpty)
        .toList(growable: false);
    params = uri.queryParameters;
  } catch (_) {
    // Битая percent-кодировка (включая одиночные суррогаты UTF-8) не должна
    // приводить к исключению — такая ссылка считается некорректной.
    return const DeepLinkAction.unknown();
  }

  switch (host) {
    case 'open':
      String? candidate;
      if (segments.isNotEmpty) {
        candidate = segments.first;
      } else {
        final rawTab = params['tab']?.trim().toLowerCase();
        if (rawTab != null && rawTab.isNotEmpty) {
          candidate = rawTab;
        }
      }
      if (candidate == null) {
        return const DeepLinkAction(
          kind: DeepLinkKind.openTab,
          tab: 'dashboard',
        );
      }
      if (segments.length > 1) {
        return const DeepLinkAction.unknown();
      }
      final tab = _tabAliases[candidate];
      if (tab == null) {
        return const DeepLinkAction.unknown();
      }
      return DeepLinkAction(kind: DeepLinkKind.openTab, tab: tab);
    case 'clipboard':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.clipboard),
      );
    case 'quick-share':
    case 'quickshare':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.quickShare),
      );
    case 'photo-backup':
    case 'photobackup':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.photoBackup),
      );
    case 'sync':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.syncNow),
      );
    case 'pause':
    case 'toggle-pause':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.togglePause),
      );
    case 'lock':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.lock),
      );
    case 'search':
      return _requireNoPayload(
        segments,
        params,
        const DeepLinkAction(kind: DeepLinkKind.search),
      );
    case 'send':
      if (segments.isNotEmpty) {
        return const DeepLinkAction.unknown();
      }
      final text = (params['text'] ?? '').trim();
      if (text.isEmpty ||
          text.length > maxDeepLinkTextLength ||
          _controlChars.hasMatch(text)) {
        return const DeepLinkAction.unknown();
      }
      return DeepLinkAction(kind: DeepLinkKind.sendText, text: text);
    default:
      // Сокращённая форма: lansync://chat или lansync://logs.
      final tab = _tabAliases[host];
      if (tab != null && segments.isEmpty) {
        return DeepLinkAction(kind: DeepLinkKind.openTab, tab: tab);
      }
      return const DeepLinkAction.unknown();
  }
}

DeepLinkAction _requireNoPayload(
  List<String> segments,
  Map<String, String> params,
  DeepLinkAction action,
) {
  if (segments.isNotEmpty || params.isNotEmpty) {
    return const DeepLinkAction.unknown();
  }
  return action;
}

/// Строит каноническую ссылку `lansync://open/<tab>` для вкладки.
String buildOpenTabLink(String tab) {
  final normalized = _tabAliases[tab.toLowerCase()] ?? 'dashboard';
  return 'lansync://open/$normalized';
}

/// Строит ссылку отправки текста через LAN Clipboard.
String buildSendTextLink(String text) {
  final trimmed = text.trim();
  if (trimmed.isEmpty ||
      trimmed.length > maxDeepLinkTextLength ||
      _controlChars.hasMatch(trimmed)) {
    throw ArgumentError.value(text, 'text', 'Некорректный текст для ссылки');
  }
  return Uri(
    scheme: 'lansync',
    host: 'send',
    queryParameters: <String, String>{'text': trimmed},
  ).toString();
}
