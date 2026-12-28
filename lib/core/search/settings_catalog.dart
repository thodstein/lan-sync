/// Единый каталог разделов и настроек LAN Sync для поиска по настройкам
/// (Ctrl+/) и глобальной командной палитры (Ctrl+K).
///
/// Не зависит от Flutter: иконки и действия подставляются UI-слоем по
/// идентификатору [SettingsCatalogItem.section].
library;

/// Описание раздела/настройки в каталоге.
class SettingsCatalogItem {
  const SettingsCatalogItem({
    required this.section,
    required this.title,
    required this.subtitle,
    required this.keywords,
    this.androidOnly = false,
    this.wifiDirectOnly = false,
  });

  /// Идентификатор якоря на экране «Устройства и безопасность» либо
  /// специальный раздел (`themeStudio` — студия темы).
  final String section;
  final String title;
  final String subtitle;
  final String keywords;
  final bool androidOnly;
  final bool wifiDirectOnly;
}

/// Каталог реальных настроек приложения (единый источник для поиска).
const List<SettingsCatalogItem> lanSyncSettingsCatalog = <SettingsCatalogItem>[
  SettingsCatalogItem(
    section: 'appearance',
    title: 'Оформление, язык и тема',
    subtitle: 'Язык интерфейса, светлая/тёмная тема и акцентный цвет',
    keywords: 'appearance language theme язык тема оформление акцент de es en ru dark light',
  ),
  SettingsCatalogItem(
    section: 'themeStudio',
    title: 'Тема, иконки и анимации',
    subtitle: 'Студия оформления: акценты, стиль значков и плавность анимаций',
    keywords: 'theme studio тема иконки анимации акцент оформление motion icons brand mono classic',
  ),
  SettingsCatalogItem(
    section: 'pairing',
    title: 'Сопряжение устройств',
    subtitle: 'QR-код, 6-значный код и список сопряжённых устройств',
    keywords: 'pairing qr сопряжение код устройства paired',
  ),
  SettingsCatalogItem(
    section: 'trustedNetworks',
    title: 'Доверенные Wi-Fi сети',
    subtitle: 'SSID/BSSID и автосинхронизация только в доверенных Wi-Fi сетях',
    keywords: 'wifi networks trusted ssid bssid доверенные сети wi-fi',
  ),
  SettingsCatalogItem(
    section: 'securityLock',
    title: 'Биометрия, PIN и автоблокировка',
    subtitle: 'Вход по биометрии, смена PIN-кода и таймаут автоблокировки',
    keywords: 'biometrics pin lock пароль блокировка биометрия pin',
  ),
  SettingsCatalogItem(
    section: 'recoveryKey',
    title: 'Recovery Key Vault',
    subtitle: 'Ключ восстановления Vault: создать, перегенерировать, восстановить доступ',
    keywords: 'recovery key vault восстановление ключ фраза 25 слов',
  ),
  SettingsCatalogItem(
    section: 'notifications',
    title: 'Зеркалирование уведомлений',
    subtitle: 'Уведомления Android на ПК, только важные и игнор-список',
    keywords: 'notifications уведомления зеркалирование android important',
  ),
  SettingsCatalogItem(
    section: 'autofill',
    title: 'Автозаполнение Android (Autofill)',
    subtitle: 'Пароли и TOTP в приложениях и браузере на Android',
    keywords: 'autofill автозаполнение пароли totp android',
    androidOnly: true,
  ),
  SettingsCatalogItem(
    section: 'conflict',
    title: 'Конфликты файлов',
    subtitle: 'Политика при конфликте версий файлов',
    keywords: 'conflict конфликты файлов политика версии',
  ),
  SettingsCatalogItem(
    section: 'quietHours',
    title: 'Тихие часы и расписание',
    subtitle: 'Тихие часы, дни синхронизации и лимит размера файла',
    keywords: 'quiet hours тихие часы расписание дни лимит',
  ),
  SettingsCatalogItem(
    section: 'automation',
    title: 'Правила автоматизации (Rules Engine 3.0)',
    subtitle: 'Триггеры, действия, cron, скрипты и история срабатываний',
    keywords: 'rules automation правила автоматизация cron скрипты',
  ),
  SettingsCatalogItem(
    section: 'wifiDirect',
    title: 'Wi-Fi Direct (без роутера)',
    subtitle: 'Прямое подключение к Android-устройству без Wi-Fi роутера',
    keywords: 'wifi direct p2p wi-fi direct без роутера android',
    wifiDirectOnly: true,
  ),
  SettingsCatalogItem(
    section: 'diagnostics',
    title: 'Диагностика, разрешения и автозапуск',
    subtitle: 'Сеть, мастер разрешений Android, автозапуск и брандмауэр',
    keywords:
        'diagnostics permissions autostart диагностика разрешения автозапуск',
  ),
  SettingsCatalogItem(
    section: 'webAccess',
    title: 'Веб-доступ, PWA и HTTPS (TLS)',
    subtitle: 'Веб-кабинет, гостевой приём файлов, QR-вход и TLS',
    keywords: 'web access pwa tls https веб-кабинет гостевой qr',
  ),
  SettingsCatalogItem(
    section: 'relay',
    title: 'Удалённый доступ через relay',
    subtitle: 'Relay-туннель NAT traversal и статус подключения',
    keywords: 'relay remote доступ туннель nat traversal',
  ),
  SettingsCatalogItem(
    section: 'reliability',
    title: 'Резервные копии 3-2-1, аудит и самовосстановление',
    subtitle: 'Шифрованные бэкапы, аудит безопасности и восстановление',
    keywords: 'backup audit reliability резервные копии аудит самовосстановление 3-2-1 backup',
  ),
  SettingsCatalogItem(
    section: 'settingsBackup',
    title: 'Резервная копия настроек',
    subtitle: 'Экспорт и импорт переносимых настроек без секретов',
    keywords: 'settings backup export import настройки экспорт импорт',
  ),
  SettingsCatalogItem(
    section: 'updates',
    title: 'Обновления приложения',
    subtitle: 'Канал stable/beta, автопроверка, установка и откат',
    keywords: 'updates stable beta обновления откат канал',
  ),
  SettingsCatalogItem(
    section: 'onboarding',
    title: 'Мастер настройки заново',
    subtitle: 'Язык, тема, папки, сопряжение и резервные копии за 5 шагов',
    keywords:
        'onboarding wizard мастер настройки онбординг запуск языка тема папки',
  ),
];
