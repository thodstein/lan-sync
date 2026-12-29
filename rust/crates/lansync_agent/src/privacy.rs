//! Privacy Gate экрана: чёрный список окон (менеджеры паролей, банки,
//! STRICT_LOCAL-каталоги, DocRadar) → только локальный VLM, облако запрещено.

/// Окно/приложение на экране.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WindowInfo {
    pub title: String,
    pub process_name: String,
    /// Категория/метка контента (например, `DocRadar`, `STRICT_LOCAL`,
    /// `Passwords`, `Banking`).
    pub category: Option<String>,
}

impl WindowInfo {
    pub fn new(title: impl Into<String>, process_name: impl Into<String>) -> Self {
        Self {
            title: title.into(),
            process_name: process_name.into(),
            category: None,
        }
    }

    pub fn with_category(mut self, category: impl Into<String>) -> Self {
        self.category = Some(category.into());
        self
    }
}

/// Решение по окну.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ScreenPrivacyDecision {
    /// Обычное окно: облачный VLM допустим.
    CloudAllowed,
    /// Чувствительное окно: только локальный VLM, облако/боты запрещены.
    LocalOnlyVlm,
}

impl ScreenPrivacyDecision {
    pub fn cloud_allowed(self) -> bool {
        self == Self::CloudAllowed
    }
}

/// Ключевые слова чёрного списка по умолчанию (в нижнем регистре).
pub const DEFAULT_BLACKLIST_KEYWORDS: &[&str] = &[
    "keepass",
    "bitwarden",
    "1password",
    "lastpass",
    "dashlane",
    "password manager",
    "passwords",
    "kdbx",
    "парол",
    "keychain",
    "связка ключей",
    "сбербанк",
    "сбер ",
    "sberbank",
    "тинькофф",
    "tinkoff",
    "alfabank",
    "альфа-банк",
    "bank",
    "банк",
    "docradar",
    "vault",
];

/// Категории, для которых облако запрещено всегда.
pub const DEFAULT_LOCAL_ONLY_CATEGORIES: &[&str] = &[
    "docradar",
    "strict_local",
    "passwords",
    "banking",
    "vault",
    "secret",
];

/// Privacy Gate экрана.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ScreenPrivacyGate {
    blacklist_keywords: Vec<String>,
    local_only_categories: Vec<String>,
}

impl Default for ScreenPrivacyGate {
    fn default() -> Self {
        Self::default_gate()
    }
}

impl ScreenPrivacyGate {
    /// Шлюз по умолчанию с чёрным списком менеджеров паролей/банков/DocRadar.
    pub fn default_gate() -> Self {
        Self::new(
            DEFAULT_BLACKLIST_KEYWORDS.iter().map(|s| s.to_string()),
            DEFAULT_LOCAL_ONLY_CATEGORIES.iter().map(|s| s.to_string()),
        )
    }

    /// Собственный шлюз (ключевые слова и категории приводятся к нижнему
    /// регистру).
    pub fn new(
        blacklist_keywords: impl IntoIterator<Item = String>,
        local_only_categories: impl IntoIterator<Item = String>,
    ) -> Self {
        Self {
            blacklist_keywords: blacklist_keywords
                .into_iter()
                .map(|k| k.to_lowercase())
                .filter(|k| !k.trim().is_empty())
                .collect(),
            local_only_categories: local_only_categories
                .into_iter()
                .map(|c| c.to_lowercase())
                .filter(|c| !c.trim().is_empty())
                .collect(),
        }
    }

    /// Причина блокировки облака (для аудит-журнала без содержимого окна).
    pub fn match_reason(&self, window: &WindowInfo) -> Option<String> {
        if let Some(category) = &window.category {
            let lower = category.to_lowercase();
            if self.local_only_categories.iter().any(|c| lower.contains(c)) {
                return Some(format!("category:{lower}"));
            }
        }
        let title = window.title.to_lowercase();
        let process = window.process_name.to_lowercase();
        for keyword in &self.blacklist_keywords {
            if title.contains(keyword) || process.contains(keyword) {
                return Some(format!("keyword:{keyword}"));
            }
        }
        None
    }

    /// Решение по окну.
    pub fn evaluate(&self, window: &WindowInfo) -> ScreenPrivacyDecision {
        if self.match_reason(window).is_some() {
            ScreenPrivacyDecision::LocalOnlyVlm
        } else {
            ScreenPrivacyDecision::CloudAllowed
        }
    }

    /// Разрешён ли облачный VLM для этого окна.
    pub fn cloud_vlm_allowed(&self, window: &WindowInfo) -> bool {
        self.evaluate(window).cloud_allowed()
    }

    /// Локальный VLM разрешён всегда (в том числе для чувствительных окон).
    pub fn local_vlm_allowed(&self, _window: &WindowInfo) -> bool {
        true
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn password_managers_are_local_only() {
        let gate = ScreenPrivacyGate::default_gate();
        for (title, process) in [
            ("KeePassXC — База.kdbx", "KeePassXC.exe"),
            ("Bitwarden", "Bitwarden.exe"),
            ("1Password", "1Password.exe"),
            ("Passwords — Chrome", "chrome.exe"),
            ("Менеджер паролей", "app.exe"),
        ] {
            let w = WindowInfo::new(title, process);
            assert_eq!(
                gate.evaluate(&w),
                ScreenPrivacyDecision::LocalOnlyVlm,
                "{title}"
            );
            assert!(!gate.cloud_vlm_allowed(&w));
            assert!(gate.local_vlm_allowed(&w));
            assert!(gate.match_reason(&w).is_some());
        }
    }

    #[test]
    fn banks_and_docradar_and_strict_local_are_local_only() {
        let gate = ScreenPrivacyGate::default_gate();
        let bank = WindowInfo::new("Сбербанк Онлайн — платежи", "browser.exe");
        assert_eq!(gate.evaluate(&bank), ScreenPrivacyDecision::LocalOnlyVlm);
        assert!(gate.match_reason(&bank).unwrap().starts_with("keyword:"));

        let tinkoff = WindowInfo::new("Тинькофф Банк", "chrome.exe");
        assert!(!gate.cloud_vlm_allowed(&tinkoff));

        // DocRadar по категории (заголовок может быть нейтральным).
        let doc = WindowInfo::new("Отчёт за декабрь", "lansync.exe").with_category("DocRadar");
        assert_eq!(gate.evaluate(&doc), ScreenPrivacyDecision::LocalOnlyVlm);
        assert!(gate.match_reason(&doc).unwrap().starts_with("category:"));

        // STRICT_LOCAL каталог/просмотрщик.
        let strict = WindowInfo::new("Личное", "Photos.exe").with_category("STRICT_LOCAL");
        assert_eq!(gate.evaluate(&strict), ScreenPrivacyDecision::LocalOnlyVlm);

        // Пароль в заголовке обычного блокнота — тоже local-only.
        let notepad = WindowInfo::new("passwords.txt — Notepad", "notepad.exe");
        assert!(!gate.cloud_vlm_allowed(&notepad));
    }

    #[test]
    fn ordinary_windows_allow_cloud_vlm() {
        let gate = ScreenPrivacyGate::default_gate();
        for w in [
            WindowInfo::new("notes.txt — Notepad", "notepad.exe"),
            WindowInfo::new("Проводник — Фото", "explorer.exe"),
            WindowInfo::new("Калькулятор", "calc.exe"),
            WindowInfo::new("", "unknown.exe"),
            WindowInfo::new("Visual Studio Code", "Code.exe").with_category("development"),
        ] {
            assert_eq!(gate.evaluate(&w), ScreenPrivacyDecision::CloudAllowed);
            assert!(gate.cloud_vlm_allowed(&w));
            assert!(gate.match_reason(&w).is_none());
            assert!(gate.local_vlm_allowed(&w));
        }
    }

    #[test]
    fn custom_gate_and_empty_inputs() {
        let gate = ScreenPrivacyGate::new(
            vec!["MySecretApp".to_string(), " ".to_string()],
            vec!["Confidential".to_string()],
        );
        let secret = WindowInfo::new("Главное окно", "mysecretapp.exe");
        assert!(!gate.cloud_vlm_allowed(&secret));
        let cat = WindowInfo::new("Окно", "app.exe").with_category("confidential-report");
        assert!(!gate.cloud_vlm_allowed(&cat));
        let normal = WindowInfo::new("Окно", "app.exe");
        assert!(gate.cloud_vlm_allowed(&normal));
        // Трейт Default делегирует default_gate().
        let default_gate = ScreenPrivacyGate::default();
        assert!(!default_gate.cloud_vlm_allowed(&WindowInfo::new("KeePassXC", "KeePassXC.exe")));
        // Регистр не важен (включая кириллицу).
        let gate = ScreenPrivacyGate::default_gate();
        let upper = WindowInfo::new("СБЕРБАНК", "APP.EXE");
        assert!(!gate.cloud_vlm_allowed(&upper));
    }
}
