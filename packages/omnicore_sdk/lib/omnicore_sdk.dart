/// OmniCore Module SDK для LAN Sync v2.0.
///
/// Контракты модуля (`CoreHost`, `PowerHost`, `VramOrchestrator`, `AiRouter`,
/// `TelegramTransport`, `VoiceHost`, `ClipboardHost`, `ProHost`), строгий
/// манифест модуля, адаптер к OmniCore-хосту и автономный standalone-хост.
library;

export 'src/adapter.dart';
export 'src/contracts.dart';
export 'src/manifest.dart';
export 'src/omnicore_contract_v1.dart';
export 'src/standalone_host.dart';
