/// Модель и контроллер мастера первого запуска LAN Sync 2.0.
///
/// Вынесены из виджета, чтобы шаги, черновик и валидация тестировались без
/// платформенных плагинов и UI.
library;

import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Идентификаторы профилей использования из мастера.
class OnboardingProfiles {
  OnboardingProfiles._();

  static const String personal = 'personal';
  static const String work = 'work';
  static const String media = 'media';

  static const List<String> values = <String>[personal, work, media];

  static String normalize(String? raw) {
    final value = (raw ?? '').trim().toLowerCase();
    return values.contains(value) ? value : personal;
  }

  /// Категории файлов по умолчанию для профиля.
  static Set<String> defaultCategories(String profile) {
    switch (normalize(profile)) {
      case work:
        return <String>{'documents', 'custom'};
      case media:
        return <String>{'photos', 'screenshots', 'videos'};
      default:
        return <String>{'photos', 'screenshots', 'videos', 'documents'};
    }
  }
}

/// Черновик настроек, выбранных пользователем в мастере.
class OnboardingDraft {
  OnboardingDraft({
    this.language = 'system',
    this.themeMode = 'system',
    this.accent = 'teal',
    String usageProfile = OnboardingProfiles.personal,
    Set<String>? categories,
    this.rootFolderPath = '',
    this.bandwidthLimitMbPerSec = 0,
    this.batteryThreshold = 20,
    this.videoOnlyWhileCharging = false,
    this.backupReminderEnabled = true,
    this.backupScheduleEnabled = false,
    this.iconVariant = 'brand',
    this.motionEnabled = true,
  }) : usageProfile = OnboardingProfiles.normalize(usageProfile),
       categories = <String>{
         ...(categories ?? OnboardingProfiles.defaultCategories(usageProfile)),
       };

  String language;
  String themeMode;
  String accent;
  String usageProfile;
  Set<String> categories;
  String rootFolderPath;
  int bandwidthLimitMbPerSec;
  int batteryThreshold;
  bool videoOnlyWhileCharging;
  bool backupReminderEnabled;
  bool backupScheduleEnabled;
  String iconVariant;
  bool motionEnabled;

  /// Восстанавливает черновик из JSON-профиля (неизвестные поля игнорируются).
  factory OnboardingDraft.fromJson(Map<String, dynamic> json) {
    final rawCategories = json['categories'];
    final categories = <String>{};
    if (rawCategories is List) {
      for (final item in rawCategories) {
        final value = '${item ?? ''}'.trim();
        if (value.isNotEmpty) {
          categories.add(value);
        }
      }
    }
    final profile = OnboardingProfiles.normalize(
      '${json['usageProfile'] ?? json['role'] ?? OnboardingProfiles.personal}',
    );
    final bandwidth = (json['bandwidthLimitMbPerSec'] as num?)?.toInt() ?? 0;
    final battery = (json['batteryThreshold'] as num?)?.toInt() ?? 20;
    return OnboardingDraft(
      language: _validLanguage('${json['language'] ?? 'system'}'),
      themeMode: _validThemeMode('${json['themeMode'] ?? 'system'}'),
      accent: _validAccent('${json['accent'] ?? 'teal'}'),
      usageProfile: profile,
      categories: categories.isEmpty
          ? OnboardingProfiles.defaultCategories(profile)
          : categories,
      rootFolderPath: '${json['rootFolderPath'] ?? ''}',
      bandwidthLimitMbPerSec: bandwidth < 0 ? 0 : bandwidth,
      batteryThreshold: battery.clamp(0, 100),
      videoOnlyWhileCharging: json['videoOnlyWhileCharging'] == true,
      backupReminderEnabled: json['backupReminderEnabled'] != false,
      backupScheduleEnabled: json['backupScheduleEnabled'] == true,
      iconVariant:
          const <String>{
            'brand',
            'mono',
            'classic',
          }.contains('${json['iconVariant']}')
          ? '${json['iconVariant']}'
          : 'brand',
      motionEnabled: json['motionEnabled'] != false,
    );
  }

  static String _validLanguage(String raw) {
    const allowed = <String>{'system', 'ru', 'en', 'de', 'es'};
    return allowed.contains(raw) ? raw : 'system';
  }

  static String _validThemeMode(String raw) {
    const allowed = <String>{'system', 'light', 'dark'};
    return allowed.contains(raw) ? raw : 'system';
  }

  static String _validAccent(String raw) {
    const allowed = <String>{'teal', 'blue', 'indigo', 'violet', 'orange'};
    return allowed.contains(raw) ? raw : 'teal';
  }

  Map<String, dynamic> toJson({bool completed = false}) {
    return <String, dynamic>{
      'version': OnboardingController.version,
      'language': language,
      'themeMode': themeMode,
      'accent': accent,
      'usageProfile': usageProfile,
      'role': usageProfile,
      'categories': categories.toList(growable: false)..sort(),
      'rootFolderPath': rootFolderPath.trim(),
      'bandwidthLimitMbPerSec': bandwidthLimitMbPerSec,
      'batteryThreshold': batteryThreshold,
      'videoOnlyWhileCharging': videoOnlyWhileCharging,
      'backupReminderEnabled': backupReminderEnabled,
      'backupScheduleEnabled': backupScheduleEnabled,
      'iconVariant': iconVariant,
      'motionEnabled': motionEnabled,
      'completed': completed,
    };
  }

  String encode({bool completed = false}) {
    return jsonEncode(toJson(completed: completed));
  }
}

/// Контроллер пошагового мастера (без обращений к БД и плагинам).
class OnboardingController extends ChangeNotifier {
  OnboardingController({
    OnboardingDraft? draft,
    this.totalSteps = defaultSteps,
    int initialStep = 0,
  }) : draft = draft ?? OnboardingDraft(),
       _step = initialStep.clamp(0, totalSteps - 1);

  static const int defaultSteps = 5;
  static const int version = 2;

  static const int profileStep = 1;
  static const int pairingStep = 2;
  static const int backupStep = 3;
  static const int doneStep = 4;

  static const List<int> bandwidthOptions = <int>[0, 2, 10, 50];
  static const List<int> batteryThresholdOptions = <int>[10, 20, 40];

  final OnboardingDraft draft;
  final int totalSteps;

  int _step;

  int get step => _step;
  bool get isFirst => _step <= 0;
  bool get isLast => _step >= totalSteps - 1;
  bool get canGoNext => !isLast;
  bool get canGoBack => !isFirst;
  double get progress => totalSteps <= 0 ? 0 : (_step + 1) / totalSteps;

  /// Переход к следующему шагу; возвращает `true`, если шаг изменился.
  bool next() {
    if (isLast) {
      return false;
    }
    _step++;
    notifyListeners();
    return true;
  }

  /// Переход к предыдущему шагу; возвращает `true`, если шаг изменился.
  bool back() {
    if (isFirst) {
      return false;
    }
    _step--;
    notifyListeners();
    return true;
  }

  /// Переход к конкретному шагу (с ограничением диапазона).
  void goTo(int step) {
    final nextStep = step.clamp(0, totalSteps - 1);
    if (nextStep == _step) {
      return;
    }
    _step = nextStep;
    notifyListeners();
  }

  void setLanguage(String value) {
    if (draft.language == value) {
      return;
    }
    draft.language = value;
    notifyListeners();
  }

  void setThemeMode(String value) {
    if (draft.themeMode == value) {
      return;
    }
    draft.themeMode = value;
    notifyListeners();
  }

  void setAccent(String value) {
    if (draft.accent == value) {
      return;
    }
    draft.accent = value;
    notifyListeners();
  }

  /// Применяет профиль использования и подставляет категории по умолчанию.
  void applyProfile(String profile) {
    final normalized = OnboardingProfiles.normalize(profile);
    final nextCategories = OnboardingProfiles.defaultCategories(normalized);
    if (draft.usageProfile == normalized &&
        setEquals(draft.categories, nextCategories)) {
      return;
    }
    draft.usageProfile = normalized;
    draft.categories = <String>{...nextCategories};
    notifyListeners();
  }

  void toggleCategory(String category) {
    final next = <String>{...draft.categories};
    if (!next.add(category)) {
      next.remove(category);
    }
    if (setEquals(next, draft.categories)) {
      return;
    }
    draft.categories = next;
    notifyListeners();
  }

  void setCategoryEnabled(String category, bool enabled) {
    final changed = enabled
        ? draft.categories.add(category)
        : draft.categories.remove(category);
    if (changed) {
      notifyListeners();
    }
  }

  bool isCategoryEnabled(String category) =>
      draft.categories.contains(category);

  void setRootFolderPath(String value) {
    if (draft.rootFolderPath == value) {
      return;
    }
    draft.rootFolderPath = value;
    notifyListeners();
  }

  void setBandwidthLimit(int value) {
    final normalized = value < 0 ? 0 : value;
    if (draft.bandwidthLimitMbPerSec == normalized) {
      return;
    }
    draft.bandwidthLimitMbPerSec = normalized;
    notifyListeners();
  }

  void setBatteryThreshold(int value) {
    final normalized = value.clamp(0, 100);
    if (draft.batteryThreshold == normalized) {
      return;
    }
    draft.batteryThreshold = normalized;
    notifyListeners();
  }

  void setVideoOnlyWhileCharging(bool value) {
    if (draft.videoOnlyWhileCharging == value) {
      return;
    }
    draft.videoOnlyWhileCharging = value;
    notifyListeners();
  }

  void setBackupReminderEnabled(bool value) {
    if (draft.backupReminderEnabled == value) {
      return;
    }
    draft.backupReminderEnabled = value;
    notifyListeners();
  }

  void setBackupScheduleEnabled(bool value) {
    if (draft.backupScheduleEnabled == value) {
      return;
    }
    draft.backupScheduleEnabled = value;
    notifyListeners();
  }

  /// Сбрасывает шаг к началу (для повторного открытия мастера).
  void reset() {
    _step = 0;
    notifyListeners();
  }
}
