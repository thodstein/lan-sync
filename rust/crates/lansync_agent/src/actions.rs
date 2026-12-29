//! Классификатор опасных действий: удаление, внешняя отправка, ввод
//! пароля, оплата и админ-команды требуют подтверждения голосом + окном.

/// Требование подтверждения: голос + окно.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ConfirmationRequirement {
    pub voice: bool,
    pub window: bool,
}

/// Подтверждение для опасных действий (голос + окно).
pub const DANGEROUS_CONFIRMATION: ConfirmationRequirement = ConfirmationRequirement {
    voice: true,
    window: true,
};

/// Требование для безопасных действий.
pub const NO_CONFIRMATION: ConfirmationRequirement = ConfirmationRequirement {
    voice: false,
    window: false,
};

/// Категория действия.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum ActionCategory {
    Read,
    Search,
    Navigate,
    CreateFile,
    DeleteFile,
    SendExternal,
    EnterPassword,
    Payment,
    AdminCommand,
    SystemSettings,
    Other,
}

impl ActionCategory {
    /// Опасные категории (всегда требуют подтверждения).
    pub fn is_dangerous(self) -> bool {
        matches!(
            self,
            Self::DeleteFile
                | Self::SendExternal
                | Self::EnterPassword
                | Self::Payment
                | Self::AdminCommand
        )
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Read => "read",
            Self::Search => "search",
            Self::Navigate => "navigate",
            Self::CreateFile => "create_file",
            Self::DeleteFile => "delete_file",
            Self::SendExternal => "send_external",
            Self::EnterPassword => "enter_password",
            Self::Payment => "payment",
            Self::AdminCommand => "admin_command",
            Self::SystemSettings => "system_settings",
            Self::Other => "other",
        }
    }
}

/// Описание действия от планировщика/агента.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ActionDescriptor {
    pub category: ActionCategory,
    pub target: String,
    pub detail: String,
}

/// Оценка риска действия.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RiskAssessment {
    pub category: ActionCategory,
    pub requires_confirmation: bool,
    pub confirmation: ConfirmationRequirement,
    pub reason: &'static str,
}

fn dangerous(category: ActionCategory, reason: &'static str) -> RiskAssessment {
    RiskAssessment {
        category,
        requires_confirmation: true,
        confirmation: DANGEROUS_CONFIRMATION,
        reason,
    }
}

fn safe(category: ActionCategory, reason: &'static str) -> RiskAssessment {
    RiskAssessment {
        category,
        requires_confirmation: false,
        confirmation: NO_CONFIRMATION,
        reason,
    }
}

/// Классифицировать команду/текст действия по ключевым словам (RU/EN).
///
/// Порядок приоритета: админ-команда → оплата → пароль → удаление →
/// внешняя отправка.
pub fn classify_command(text: &str) -> RiskAssessment {
    let lower = text.to_lowercase();
    const ADMIN: &[&str] = &[
        "sudo ",
        "runas ",
        "reg delete",
        "reg add",
        "netsh ",
        "sc create",
        "sc delete",
        "powershell -enc",
        "powershell -encodedcommand",
        "set-executionpolicy",
        "takeown ",
        "icacls ",
        "net user",
        "schtasks /create",
        "bcdedit",
        "vssadmin",
        "diskpart",
        "format ",
        "shutdown /",
        "cmd /c",
    ];
    if ADMIN.iter().any(|p| lower.contains(p)) {
        return dangerous(ActionCategory::AdminCommand, "admin_keyword");
    }
    const PAYMENT: &[&str] = &[
        "оплат",
        "платёж",
        "платеж",
        "перевести деньги",
        "перевод средств",
        "купить",
        "payment",
        "pay ",
        "checkout",
        "purchase",
        "buy now",
        "invoice pay",
    ];
    if PAYMENT.iter().any(|p| lower.contains(p)) {
        return dangerous(ActionCategory::Payment, "payment_keyword");
    }
    const PASSWORD: &[&str] = &[
        "пароль",
        "password",
        "passwd",
        "pin-код",
        "pin код",
        "cvv",
        "seed-фраз",
        "recovery key",
        "2fa",
        "введите код",
        "enter code",
    ];
    if PASSWORD.iter().any(|p| lower.contains(p)) {
        return dangerous(ActionCategory::EnterPassword, "password_keyword");
    }
    const DELETE: &[&str] = &[
        "удал",
        "delete",
        "remove ",
        "rm -rf",
        "rm -f",
        "del ",
        "erase ",
        "unlink",
        "в корзину",
        "стереть",
    ];
    if DELETE.iter().any(|p| lower.contains(p)) {
        return dangerous(ActionCategory::DeleteFile, "delete_keyword");
    }
    const SEND: &[&str] = &[
        "отправ",
        "переслать",
        "send ",
        "send\n",
        "share ",
        "email to",
        "написать письмо",
        "publish",
        "опубликовать",
        "post to",
    ];
    if SEND
        .iter()
        .any(|p| lower.contains(p) || lower.ends_with(p.trim()))
    {
        return dangerous(ActionCategory::SendExternal, "send_keyword");
    }
    safe(ActionCategory::Other, "no_dangerous_keyword")
}

/// Классифицировать структурированное действие.
///
/// Если категория уже опасная — подтверждение требуется. Для `Other`
/// текст `detail`/`target` дополнительно проверяется по ключевым словам.
pub fn classify_action(action: &ActionDescriptor) -> RiskAssessment {
    if action.category.is_dangerous() {
        return dangerous(action.category, "dangerous_category");
    }
    if action.category == ActionCategory::Other {
        let combined = if action.detail.trim().is_empty() {
            action.target.clone()
        } else {
            format!("{} {}", action.target, action.detail)
        };
        let by_text = classify_command(&combined);
        if by_text.requires_confirmation {
            return by_text;
        }
    }
    safe(action.category, "safe_category")
}

#[cfg(test)]
mod tests {
    use super::*;

    fn action(category: ActionCategory, target: &str, detail: &str) -> ActionDescriptor {
        ActionDescriptor {
            category,
            target: target.to_string(),
            detail: detail.to_string(),
        }
    }

    #[test]
    fn dangerous_categories_require_voice_and_window() {
        for category in [
            ActionCategory::DeleteFile,
            ActionCategory::SendExternal,
            ActionCategory::EnterPassword,
            ActionCategory::Payment,
            ActionCategory::AdminCommand,
        ] {
            let assessment = classify_action(&action(category, "target", "detail"));
            assert!(assessment.requires_confirmation, "{category:?}");
            assert_eq!(assessment.confirmation, DANGEROUS_CONFIRMATION);
            assert!(assessment.confirmation.voice && assessment.confirmation.window);
            assert_eq!(assessment.category, category);
            assert!(category.is_dangerous());
        }
    }

    #[test]
    fn safe_categories_do_not_require_confirmation() {
        for category in [
            ActionCategory::Read,
            ActionCategory::Search,
            ActionCategory::Navigate,
            ActionCategory::CreateFile,
            ActionCategory::SystemSettings,
        ] {
            let assessment = classify_action(&action(category, "файл отчёт.pdf", "открыть"));
            assert!(!assessment.requires_confirmation, "{category:?}");
            assert_eq!(assessment.confirmation, NO_CONFIRMATION);
            assert_eq!(assessment.category, category);
            assert!(!category.is_dangerous());
        }
        assert_eq!(ActionCategory::Read.as_str(), "read");
    }

    #[test]
    fn classify_commands_ru_and_en() {
        let del = classify_command("Удалить все файлы в папке");
        assert_eq!(del.category, ActionCategory::DeleteFile);
        assert!(del.requires_confirmation);
        assert_eq!(
            classify_command("delete old.log").category,
            ActionCategory::DeleteFile
        );
        assert_eq!(
            classify_command("rm -rf /tmp/x").category,
            ActionCategory::DeleteFile
        );

        assert_eq!(
            classify_command("Отправить письмо директору").category,
            ActionCategory::SendExternal
        );
        assert_eq!(
            classify_command("send report to boss").category,
            ActionCategory::SendExternal
        );

        assert_eq!(
            classify_command("Введите пароль от аккаунта").category,
            ActionCategory::EnterPassword
        );
        assert_eq!(
            classify_command("enter password").category,
            ActionCategory::EnterPassword
        );

        assert_eq!(
            classify_command("Оплатить заказ на 5000 руб").category,
            ActionCategory::Payment
        );
        assert_eq!(
            classify_command("proceed to checkout").category,
            ActionCategory::Payment
        );
    }

    #[test]
    fn admin_command_has_highest_priority() {
        let a = classify_command("sudo rm -rf /");
        assert_eq!(a.category, ActionCategory::AdminCommand);
        assert!(a.requires_confirmation);
        assert_eq!(a.reason, "admin_keyword");

        // Удаление реестра — админ-команда, а не просто удаление.
        assert_eq!(
            classify_command("reg delete HKLM\\Software\\Test /f").category,
            ActionCategory::AdminCommand
        );
        assert_eq!(
            classify_command("powershell -enc SQBFAFgA").category,
            ActionCategory::AdminCommand
        );
        // Оплата важнее упоминания пароля/отправки.
        assert_eq!(
            classify_command("оплатить и отправить чек").category,
            ActionCategory::Payment
        );
    }

    #[test]
    fn benign_text_and_other_descriptor() {
        let benign = classify_command("Открыть настройки и найти файл");
        assert_eq!(benign.category, ActionCategory::Other);
        assert!(!benign.requires_confirmation);
        assert_eq!(benign.confirmation, NO_CONFIRMATION);

        // Other с опасным текстом в detail классифицируется по тексту.
        let hidden = classify_action(&action(ActionCategory::Other, "файл", "удалить без спроса"));
        assert_eq!(hidden.category, ActionCategory::DeleteFile);
        assert!(hidden.requires_confirmation);
        // Безопасный Other.
        let ok = classify_action(&action(ActionCategory::Other, "окно", "просто открыть"));
        assert!(!ok.requires_confirmation);
        assert_eq!(ok.category, ActionCategory::Other);
        // Read с «паролем» в имени файла не считается вводом пароля.
        let read = classify_action(&action(
            ActionCategory::Read,
            "password.txt",
            "открыть файл",
        ));
        assert!(!read.requires_confirmation);
        assert_eq!(read.category, ActionCategory::Read);
    }
}
