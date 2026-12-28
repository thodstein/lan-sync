/// Интеграция с Windows: системный трей, сворачивание при закрытии, автозапуск.
// ignore_for_file: deprecated_member_use
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:launch_at_startup/legacy.dart' as startup_legacy;
import 'package:tray_manager/legacy.dart' as tray_legacy;
import 'package:window_manager/legacy.dart' as window_legacy;

/// Трей-сервис Windows: контекстное меню «Открыть», «Синхронизировать сейчас»,
/// «Пауза / Возобновить», «Выход» и переключатель автозапуска.
class WindowsTrayService
    with tray_legacy.TrayListener, window_legacy.WindowListener {
  WindowsTrayService({
    required this.onSyncNow,
    required this.onTogglePause,
    required this.onExitRequested,
    this.startHidden = false,
  });

  /// Запуск из автозагрузки (--autostart): окно остаётся скрытым в трее.
  final bool startHidden;

  final Future<void> Function() onSyncNow;
  final Future<void> Function() onTogglePause;
  final Future<void> Function() onExitRequested;

  bool _initialized = false;
  bool _quitting = false;
  bool _paused = false;
  bool _trayReady = false;
  bool _windowReady = false;
  bool _autoStartEnabled = false;
  String _statusText = 'локальная синхронизация';

  bool get isSupported => Platform.isWindows;
  bool get isInitialized => _initialized;
  bool get isTrayReady => _trayReady;
  bool get isAutoStartEnabled => _autoStartEnabled;

  /// Инициализирует окно (window_manager) и иконку в трее (tray_manager).
  Future<void> initialize() async {
    if (!isSupported || _initialized) {
      return;
    }
    _initialized = true;
    try {
      await window_legacy.windowManager.ensureInitialized();
      final options = window_legacy.WindowOptions(
        size: const Size(1180, 780),
        minimumSize: const Size(880, 600),
        center: true,
        title: 'LAN Sync',
      );
      if (startHidden) {
        try {
          await window_legacy.windowManager.setSkipTaskbar(true);
          await window_legacy.windowManager.hide();
        } catch (_) {}
      }
      // Не блокируем запуск приложения: колбэк сработает после готовности окна.
      unawaited(
        window_legacy.windowManager.waitUntilReadyToShow(options, () async {
          if (startHidden) {
            await window_legacy.windowManager.hide();
            return;
          }
          await window_legacy.windowManager.show();
          await window_legacy.windowManager.focus();
        }),
      );
      await window_legacy.windowManager.setPreventClose(true);
      window_legacy.windowManager.addListener(this);
      _windowReady = true;
    } catch (_) {
      _windowReady = false;
    }
    await _initTray();
    await _setupAutoStart();
  }

  Future<void> _initTray() async {
    try {
      tray_legacy.trayManager.addListener(this);
      await tray_legacy.trayManager.setIcon('assets/tray_icon.ico');
      await tray_legacy.trayManager.setToolTip('LAN Sync — $_statusText');
      await _refreshMenu();
      _trayReady = true;
    } catch (_) {
      _trayReady = false;
    }
  }

  Future<void> _refreshMenu() async {
    if (!_trayReady && _initialized == false) {
      return;
    }
    try {
      final menu = tray_legacy.Menu(
        items: <tray_legacy.MenuItem>[
          tray_legacy.MenuItem(key: 'open', label: 'Открыть'),
          tray_legacy.MenuItem(key: 'sync', label: 'Синхронизировать сейчас'),
          tray_legacy.MenuItem(
            key: 'pause',
            label: _paused ? 'Возобновить' : 'Пауза',
          ),
          tray_legacy.MenuItem(key: 'exit', label: 'Выход'),
        ],
      );
      await tray_legacy.trayManager.setContextMenu(menu);
    } catch (_) {
      // Трей может быть недоступен в среде без графической оболочки.
    }
  }

  /// Обновляет подпись пункта «Пауза / Возобновить».
  Future<void> setPaused(bool paused) async {
    _paused = paused;
    await _refreshMenu();
  }

  /// Обновляет всплывающую подсказку трея текущим статусом синхронизации.
  Future<void> setStatusText(String text) async {
    final normalized = text.trim();
    _statusText = normalized.isEmpty ? 'локальная синхронизация' : normalized;
    if (!_trayReady) {
      return;
    }
    try {
      await tray_legacy.trayManager.setToolTip('LAN Sync — $_statusText');
    } catch (_) {
      // Трей может быть недоступен.
    }
  }

  /// Показывает и фокусирует главное окно.
  Future<void> showWindow() async {
    try {
      await window_legacy.windowManager.setSkipTaskbar(false);
    } catch (_) {}
    try {
      await window_legacy.windowManager.show();
      await window_legacy.windowManager.focus();
    } catch (_) {
      // Окно ещё не готово.
    }
  }

  /// Сворачивает окно в трей.
  Future<void> hideToTray() async {
    try {
      await window_legacy.windowManager.hide();
    } catch (_) {
      // Окно уже скрыто.
    }
  }

  // ---------------------------------------------------------------------------
  // tray_manager listener
  // ---------------------------------------------------------------------------

  @override
  void onTrayIconMouseDown() {
    unawaited(showWindow());
  }

  @override
  void onTrayIconRightMouseDown() {
    unawaited(_popUpMenu());
  }

  Future<void> _popUpMenu() async {
    try {
      await tray_legacy.trayManager.popUpContextMenu();
    } catch (_) {
      // Контекстное меню недоступно.
    }
  }

  @override
  void onTrayMenuItemClick(tray_legacy.MenuItem menuItem) {
    switch (menuItem.key) {
      case 'open':
        unawaited(showWindow());
      case 'sync':
        unawaited(_handleSyncNow());
      case 'pause':
        unawaited(_handleTogglePause());
      case 'exit':
        unawaited(exitApplication());
    }
  }

  Future<void> _handleSyncNow() async {
    await showWindow();
    await onSyncNow();
  }

  Future<void> _handleTogglePause() async {
    await onTogglePause();
  }

  // ---------------------------------------------------------------------------
  // window_manager listener
  // ---------------------------------------------------------------------------

  @override
  void onWindowClose() {
    if (_quitting) {
      return;
    }
    // Крестик сворачивает приложение в трей, не завершая процесс.
    unawaited(hideToTray());
  }

  // ---------------------------------------------------------------------------
  // Автозапуск вместе с ОС (launch_at_startup)
  // ---------------------------------------------------------------------------

  Future<void> _setupAutoStart() async {
    try {
      startup_legacy.launchAtStartup.setup(
        appName: 'LAN Sync',
        appPath: Platform.resolvedExecutable,
        args: const <String>['--autostart'],
      );
      _autoStartEnabled = await startup_legacy.launchAtStartup.isEnabled();
    } catch (_) {
      _autoStartEnabled = false;
    }
  }

  /// Включает/выключает автозапуск и возвращает новое состояние.
  Future<bool> setAutoStartEnabled(bool enabled) async {
    if (!isSupported) {
      return false;
    }
    try {
      if (enabled) {
        await startup_legacy.launchAtStartup.enable();
      } else {
        await startup_legacy.launchAtStartup.disable();
      }
      _autoStartEnabled = await startup_legacy.launchAtStartup.isEnabled();
    } catch (_) {
      // Приложение может быть запущено из каталога без прав на запись в реестр.
    }
    return _autoStartEnabled;
  }

  /// Перечитывает состояние автозапуска.
  Future<bool> refreshAutoStartState() async {
    if (!isSupported) {
      return false;
    }
    try {
      _autoStartEnabled = await startup_legacy.launchAtStartup.isEnabled();
    } catch (_) {
      _autoStartEnabled = false;
    }
    return _autoStartEnabled;
  }

  // ---------------------------------------------------------------------------
  // Завершение работы
  // ---------------------------------------------------------------------------

  /// Полный выход из приложения (пункт «Выход» в трее).
  Future<void> exitApplication() async {
    if (_quitting) {
      return;
    }
    _quitting = true;
    try {
      tray_legacy.trayManager.removeListener(this);
      await tray_legacy.trayManager.destroy();
    } catch (_) {
      // Трей уже уничтожен.
    }
    try {
      if (_windowReady) {
        window_legacy.windowManager.removeListener(this);
      }
      await window_legacy.windowManager.setPreventClose(false);
      await window_legacy.windowManager.destroy();
    } catch (_) {
      // Окно уже закрыто.
    }
    await onExitRequested();
    exit(0);
  }

  /// Освобождает ресурсы без закрытия приложения.
  Future<void> dispose() async {
    try {
      if (_trayReady) {
        tray_legacy.trayManager.removeListener(this);
        await tray_legacy.trayManager.destroy();
      }
    } catch (_) {}
    _trayReady = false;
  }
}
