/// Базовые перечисления LAN Sync.
library;

/// Категории синхронизируемых данных.
enum FileCategory {
  photos,
  screenshots,
  videos,
  documents,
  contacts,
  passwords,
  custom,
}

extension FileCategoryX on FileCategory {
  String get wireName => name;

  String get label {
    switch (this) {
      case FileCategory.photos:
        return 'Фото';
      case FileCategory.screenshots:
        return 'Скриншоты';
      case FileCategory.videos:
        return 'Видео';
      case FileCategory.documents:
        return 'Документы';
      case FileCategory.contacts:
        return 'Контакты';
      case FileCategory.passwords:
        return 'Пароли';
      case FileCategory.custom:
        return 'Произвольные папки';
    }
  }

  bool get isFileCategory {
    switch (this) {
      case FileCategory.photos:
      case FileCategory.screenshots:
      case FileCategory.videos:
      case FileCategory.documents:
      case FileCategory.custom:
        return true;
      case FileCategory.contacts:
      case FileCategory.passwords:
        return false;
    }
  }

  bool get isMedia =>
      this == FileCategory.photos ||
      this == FileCategory.screenshots ||
      this == FileCategory.videos;

  bool get isVaultCategory =>
      this == FileCategory.contacts || this == FileCategory.passwords;
}

FileCategory fileCategoryFromWire(String value) {
  for (final category in FileCategory.values) {
    if (category.name == value) {
      return category;
    }
  }
  return FileCategory.custom;
}

/// Направление синхронизации.
enum SyncDirection { phoneToPc, pcToPhone, bidirectional }

extension SyncDirectionX on SyncDirection {
  String get wireName => name;

  String get label {
    switch (this) {
      case SyncDirection.phoneToPc:
        return 'Телефон → ПК';
      case SyncDirection.pcToPhone:
        return 'ПК → Телефон';
      case SyncDirection.bidirectional:
        return 'Телефон ↔ ПК';
    }
  }

  String get arrow {
    switch (this) {
      case SyncDirection.phoneToPc:
        return '→';
      case SyncDirection.pcToPhone:
        return '←';
      case SyncDirection.bidirectional:
        return '↔';
    }
  }

  /// Может ли это устройство отправлять свои файлы партнёру.
  bool allowsSend({required bool localIsPc}) {
    switch (this) {
      case SyncDirection.phoneToPc:
        return !localIsPc;
      case SyncDirection.pcToPhone:
        return localIsPc;
      case SyncDirection.bidirectional:
        return true;
    }
  }

  /// Может ли это устройство принимать файлы от партнёра.
  bool allowsReceive({required bool localIsPc}) {
    switch (this) {
      case SyncDirection.phoneToPc:
        return localIsPc;
      case SyncDirection.pcToPhone:
        return !localIsPc;
      case SyncDirection.bidirectional:
        return true;
    }
  }

  static SyncDirection parse(String value) {
    for (final direction in SyncDirection.values) {
      if (direction.name == value) {
        return direction;
      }
    }
    return SyncDirection.bidirectional;
  }
}

/// Состояние файла в локальном индексе.
enum SyncFileState { pending, synced, syncing, failed, deleted }

extension SyncFileStateX on SyncFileState {
  static SyncFileState parse(String value) {
    for (final state in SyncFileState.values) {
      if (state.name == value) {
        return state;
      }
    }
    return SyncFileState.pending;
  }
}

/// Статус записи журнала.
enum SyncLogStatus { success, error, conflict, warning }

extension SyncLogStatusX on SyncLogStatus {
  String get label {
    switch (this) {
      case SyncLogStatus.success:
        return 'Успешно';
      case SyncLogStatus.error:
        return 'Ошибка';
      case SyncLogStatus.conflict:
        return 'Конфликт';
      case SyncLogStatus.warning:
        return 'Предупреждение';
    }
  }

  static SyncLogStatus parse(String value) {
    for (final status in SyncLogStatus.values) {
      if (status.name == value) {
        return status;
      }
    }
    return SyncLogStatus.error;
  }
}

/// Платформа устройства.
enum DevicePlatform { android, windows, unknown }

extension DevicePlatformX on DevicePlatform {
  String get wireName => name;

  String get label {
    switch (this) {
      case DevicePlatform.android:
        return 'Android';
      case DevicePlatform.windows:
        return 'Windows';
      case DevicePlatform.unknown:
        return 'Неизвестно';
    }
  }

  static DevicePlatform parse(String value) {
    for (final platform in DevicePlatform.values) {
      if (platform.name == value) {
        return platform;
      }
    }
    return DevicePlatform.unknown;
  }
}

/// Режим сканирования файлов.
enum ScanMode { defaultAll, selective }

extension ScanModeX on ScanMode {
  String get wireName {
    switch (this) {
      case ScanMode.defaultAll:
        return 'default';
      case ScanMode.selective:
        return 'selective';
    }
  }

  static ScanMode parse(String value) {
    return value == 'selective' ? ScanMode.selective : ScanMode.defaultAll;
  }
}

/// Общее состояние движка синхронизации.
enum EnginePhase {
  idle,
  scanning,
  connecting,
  syncing,
  paused,
  waitingForCharge,
  lowDisk,
  noPeer,
  error,
}

extension EnginePhaseX on EnginePhase {
  String get label {
    switch (this) {
      case EnginePhase.idle:
        return 'Готово';
      case EnginePhase.scanning:
        return 'Сканирование';
      case EnginePhase.connecting:
        return 'Подключение';
      case EnginePhase.syncing:
        return 'Синхронизация';
      case EnginePhase.paused:
        return 'Пауза';
      case EnginePhase.waitingForCharge:
        return 'Ожидание зарядки';
      case EnginePhase.lowDisk:
        return 'Мало места на диске';
      case EnginePhase.noPeer:
        return 'Нет сопряжённого устройства';
      case EnginePhase.error:
        return 'Ошибка';
    }
  }
}
