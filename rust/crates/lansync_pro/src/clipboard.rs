//! Continuity Clipboard: фильтр паролей/карт/кодов, затирание через 30 с,
//! шифрованная история последних 200 копирований, типы
//! текст/ссылка/таблица/скриншот.

use std::collections::VecDeque;

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use rand::rngs::OsRng;
use rand::RngCore;
use serde::{Deserialize, Serialize};

use crate::ProError;

/// Максимум записей в шифрованной истории.
pub const HISTORY_LIMIT: usize = 200;
/// Через сколько секунд затирается чувствительный буфер обмена.
pub const SENSITIVE_WIPE_SECS: i64 = 30;
const HISTORY_AAD: &[u8] = b"lansync-continuity-clipboard-v1";
const NONCE_LEN: usize = 12;

/// Тип содержимого буфера.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ClipboardKind {
    Text,
    Link,
    Table,
    Screenshot,
}

/// Содержимое буфера обмена.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "type", content = "data", rename_all = "snake_case")]
pub enum ClipboardContent {
    Text(String),
    Link(String),
    Table(Vec<Vec<String>>),
    Screenshot {
        width: u32,
        height: u32,
        digest_hex: String,
    },
}

impl ClipboardContent {
    pub fn kind(&self) -> ClipboardKind {
        match self {
            Self::Text(_) => ClipboardKind::Text,
            Self::Link(_) => ClipboardKind::Link,
            Self::Table(_) => ClipboardKind::Table,
            Self::Screenshot { .. } => ClipboardKind::Screenshot,
        }
    }
}

/// Классифицировать текст: ссылка (http/https без пробелов) или текст.
pub fn classify_text(text: &str) -> ClipboardContent {
    let trimmed = text.trim();
    let is_link = (trimmed.starts_with("http://") || trimmed.starts_with("https://"))
        && trimmed.len() > 8
        && !trimmed.chars().any(char::is_whitespace);
    if is_link {
        ClipboardContent::Link(trimmed.to_string())
    } else {
        ClipboardContent::Text(text.to_string())
    }
}

/// Причина блокировки содержимого.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum SensitivityReason {
    Password,
    BankCard,
    OtpCode,
}

fn luhn_ok(digits: &str) -> bool {
    if !(13..=19).contains(&digits.len()) || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return false;
    }
    let mut sum = 0u32;
    let mut double = false;
    for b in digits.bytes().rev() {
        let mut d = u32::from(b - b'0');
        if double {
            d *= 2;
            if d > 9 {
                d -= 9;
            }
        }
        sum += d;
        double = !double;
    }
    sum % 10 == 0
}

/// Найти в тексте номер карты, прошедший Luhn (допускаются пробелы/дефисы).
fn contains_bank_card(text: &str) -> bool {
    let mut candidate = String::new();
    let flush = |candidate: &mut String| -> bool {
        let digits: String = candidate.chars().filter(|c| c.is_ascii_digit()).collect();
        candidate.clear();
        luhn_ok(&digits)
    };
    for ch in text.chars() {
        if ch.is_ascii_digit() || ch == ' ' || ch == '-' {
            if candidate.len() < 32 {
                candidate.push(ch);
            }
        } else if flush(&mut candidate) {
            return true;
        }
    }
    flush(&mut candidate)
}

fn contains_otp(text: &str) -> bool {
    let trimmed = text.trim();
    if (6..=8).contains(&trimmed.len()) && trimmed.bytes().all(|b| b.is_ascii_digit()) {
        return true;
    }
    let lower = trimmed.to_lowercase();
    if ["код", "code", "otp"].iter().any(|k| lower.contains(k)) {
        let has_code_token = trimmed
            .split(|c: char| !c.is_ascii_digit())
            .any(|token| (4..=8).contains(&token.len()));
        if has_code_token {
            return true;
        }
    }
    false
}

fn contains_password_marker(text: &str) -> bool {
    let lower = text.to_lowercase();
    ["password", "passwd", "пароль", "pwd=", "passcode"]
        .iter()
        .any(|m| lower.contains(m))
}

/// Определить чувствительные данные в тексте.
pub fn detect_sensitive(text: &str) -> Vec<SensitivityReason> {
    let mut reasons = Vec::new();
    if contains_bank_card(text) {
        reasons.push(SensitivityReason::BankCard);
    }
    if contains_password_marker(text) {
        reasons.push(SensitivityReason::Password);
    }
    if contains_otp(text) {
        reasons.push(SensitivityReason::OtpCode);
    }
    reasons
}

/// Запись истории буфера.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ClipboardEntry {
    pub id: u64,
    pub content: ClipboardContent,
    pub copied_at_sec: i64,
}

/// Итог операции копирования.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CopyOutcome {
    /// Можно ли синхронизировать содержимое с другими устройствами.
    pub accepted_for_sync: bool,
    pub kind: ClipboardKind,
    pub sensitivity: Vec<SensitivityReason>,
    pub in_history: bool,
    /// Когда содержимое системного буфера должно быть затёрто (30 с).
    pub wipe_scheduled_at_sec: Option<i64>,
}

/// Действие для платформенного адаптера буфера.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClipboardAction {
    /// Очистить системный буфер обмена (затереть пароль/карту/код).
    ClearSystemClipboard,
}

/// Continuity Clipboard с шифрованной историей последних 200 записей.
#[derive(Debug, Clone)]
pub struct ContinuityClipboard {
    key: [u8; 32],
    history: VecDeque<ClipboardEntry>,
    next_id: u64,
    wipe_at_sec: Option<i64>,
    total_wipes: u32,
    encrypted_blob: Vec<u8>,
}

impl ContinuityClipboard {
    /// Создать с ключом шифрования истории (32 байта из SecretStore/KeyRing).
    pub fn new(key: [u8; 32]) -> Self {
        Self {
            key,
            history: VecDeque::new(),
            next_id: 1,
            wipe_at_sec: None,
            total_wipes: 0,
            encrypted_blob: Vec::new(),
        }
    }

    /// Зашифрованный снимок истории (nonce || ciphertext) для хранения на диске.
    pub fn encrypted_blob(&self) -> &[u8] {
        &self.encrypted_blob
    }

    pub fn history_len(&self) -> usize {
        self.history.len()
    }

    pub fn entries(&self) -> Vec<ClipboardEntry> {
        self.history.iter().cloned().collect()
    }

    pub fn wipe_pending_until(&self) -> Option<i64> {
        self.wipe_at_sec
    }

    pub fn total_wipes(&self) -> u32 {
        self.total_wipes
    }

    fn reencrypt(&mut self) -> Result<(), ProError> {
        let entries: Vec<ClipboardEntry> = self.history.iter().cloned().collect();
        let plaintext =
            serde_json::to_vec(&entries).map_err(|e| ProError::Serialization(e.to_string()))?;
        let mut nonce_bytes = [0u8; NONCE_LEN];
        OsRng.fill_bytes(&mut nonce_bytes);
        let cipher = ChaCha20Poly1305::new(Key::from_slice(&self.key));
        let ciphertext = cipher
            .encrypt(
                Nonce::from_slice(&nonce_bytes),
                Payload {
                    msg: &plaintext,
                    aad: HISTORY_AAD,
                },
            )
            .map_err(|_| ProError::Crypto)?;
        let mut blob = Vec::with_capacity(NONCE_LEN + ciphertext.len());
        blob.extend_from_slice(&nonce_bytes);
        blob.extend_from_slice(&ciphertext);
        self.encrypted_blob = blob;
        Ok(())
    }

    /// Расшифровать историю из снимка `nonce || ciphertext`.
    pub fn decrypt_history(key: &[u8; 32], blob: &[u8]) -> Result<Vec<ClipboardEntry>, ProError> {
        if blob.is_empty() {
            return Ok(Vec::new());
        }
        if blob.len() < NONCE_LEN + 16 {
            return Err(ProError::Crypto);
        }
        let (nonce_bytes, ciphertext) = blob.split_at(NONCE_LEN);
        let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
        let plaintext = cipher
            .decrypt(
                Nonce::from_slice(nonce_bytes),
                Payload {
                    msg: ciphertext,
                    aad: HISTORY_AAD,
                },
            )
            .map_err(|_| ProError::Crypto)?;
        serde_json::from_slice(&plaintext).map_err(|e| ProError::Serialization(e.to_string()))
    }

    fn validate_content(content: &ClipboardContent) -> Result<(), ProError> {
        match content {
            ClipboardContent::Text(text) => {
                if text.is_empty() {
                    return Err(ProError::InvalidParam("пустой текст".into()));
                }
                if text.len() > 100_000 {
                    return Err(ProError::InvalidParam("текст больше 100 КБ".into()));
                }
            }
            ClipboardContent::Link(link) => {
                if !(link.starts_with("http://") || link.starts_with("https://"))
                    || link.len() <= 8
                    || link.len() > 2048
                    || link.chars().any(|c| c.is_whitespace() || c.is_control())
                {
                    return Err(ProError::InvalidParam("некорректная ссылка".into()));
                }
            }
            ClipboardContent::Table(rows) => {
                if rows.is_empty() || rows.len() > 1_000 {
                    return Err(ProError::InvalidParam(
                        "таблица: число строк 1..=1000".into(),
                    ));
                }
                let cols = rows[0].len();
                if cols == 0 || cols > 100 || rows.iter().any(|r| r.len() != cols) {
                    return Err(ProError::InvalidParam(
                        "таблица: прямоугольная 1..=100 колонок".into(),
                    ));
                }
                if rows.iter().flatten().any(|c| c.len() > 10_000) {
                    return Err(ProError::InvalidParam("ячейка таблицы > 10 КБ".into()));
                }
            }
            ClipboardContent::Screenshot {
                width,
                height,
                digest_hex,
            } => {
                if *width == 0 || *height == 0 {
                    return Err(ProError::InvalidParam(
                        "скриншот: размеры должны быть > 0".into(),
                    ));
                }
                if digest_hex.len() != 64 || !digest_hex.bytes().all(|b| b.is_ascii_hexdigit()) {
                    return Err(ProError::InvalidParam(
                        "скриншот: digest_hex должен быть 64 hex-символа".into(),
                    ));
                }
            }
        }
        Ok(())
    }

    fn text_for_sensitivity(content: &ClipboardContent) -> Option<String> {
        match content {
            ClipboardContent::Text(t) | ClipboardContent::Link(t) => Some(t.clone()),
            ClipboardContent::Table(rows) => Some(
                rows.iter()
                    .flatten()
                    .cloned()
                    .collect::<Vec<_>>()
                    .join("\n"),
            ),
            ClipboardContent::Screenshot { .. } => None,
        }
    }

    /// Обработать новое копирование.
    ///
    /// Чувствительное содержимое (пароль/карта/код) не попадает в историю и
    /// не синхронизируется; планируется затирание системного буфера через 30 с.
    pub fn copy(
        &mut self,
        content: ClipboardContent,
        now_sec: i64,
    ) -> Result<CopyOutcome, ProError> {
        Self::validate_content(&content)?;
        let kind = content.kind();
        let sensitivity = Self::text_for_sensitivity(&content)
            .map(|t| detect_sensitive(&t))
            .unwrap_or_default();
        if !sensitivity.is_empty() {
            let deadline = now_sec + SENSITIVE_WIPE_SECS;
            self.wipe_at_sec = Some(deadline);
            return Ok(CopyOutcome {
                accepted_for_sync: false,
                kind,
                sensitivity,
                in_history: false,
                wipe_scheduled_at_sec: Some(deadline),
            });
        }
        // Обычное копирование отменяет отложенное затирание старого буфера.
        self.wipe_at_sec = None;
        let id = self.next_id;
        self.next_id = self.next_id.saturating_add(1);
        self.history.push_back(ClipboardEntry {
            id,
            content,
            copied_at_sec: now_sec,
        });
        while self.history.len() > HISTORY_LIMIT {
            self.history.pop_front();
        }
        self.reencrypt()?;
        Ok(CopyOutcome {
            accepted_for_sync: true,
            kind,
            sensitivity: Vec::new(),
            in_history: true,
            wipe_scheduled_at_sec: None,
        })
    }

    /// Часы: вернуть действие затирания, если 30 секунд истекли.
    pub fn tick(&mut self, now_sec: i64) -> Vec<ClipboardAction> {
        if let Some(deadline) = self.wipe_at_sec {
            if now_sec >= deadline {
                self.wipe_at_sec = None;
                self.total_wipes += 1;
                return vec![ClipboardAction::ClearSystemClipboard];
            }
        }
        Vec::new()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn key(byte: u8) -> [u8; 32] {
        [byte; 32]
    }

    fn text(s: &str) -> ClipboardContent {
        ClipboardContent::Text(s.to_string())
    }

    #[test]
    fn classify_text_detects_links() {
        assert_eq!(
            classify_text("  https://example.com/path?q=1  "),
            ClipboardContent::Link("https://example.com/path?q=1".into())
        );
        assert_eq!(
            classify_text("http://localhost:8080/a"),
            ClipboardContent::Link("http://localhost:8080/a".into())
        );
        assert_eq!(
            classify_text("смотри https://example.com"),
            ClipboardContent::Text("смотри https://example.com".into())
        );
        assert_eq!(classify_text("просто текст"), text("просто текст"));
        assert_eq!(classify_text("https://"), text("https://"));
        assert_eq!(
            classify_text("ftp://example.com/file"),
            text("ftp://example.com/file")
        );
        assert_eq!(
            ClipboardContent::Link("https://x.y".into()).kind(),
            ClipboardKind::Link
        );
        assert_eq!(
            ClipboardContent::Table(vec![vec!["a".into()]]).kind(),
            ClipboardKind::Table
        );
    }

    #[test]
    fn sensitive_detection_passwords_cards_codes() {
        // Пароли.
        assert!(detect_sensitive("password=hunter2").contains(&SensitivityReason::Password));
        assert!(detect_sensitive("Мой пароль: qwerty").contains(&SensitivityReason::Password));
        assert!(detect_sensitive("passwd: secret").contains(&SensitivityReason::Password));
        // Карта только с валидным Luhn.
        assert_eq!(
            detect_sensitive("4111 1111 1111 1111"),
            vec![SensitivityReason::BankCard]
        );
        assert_eq!(
            detect_sensitive("оплата 5500-0000-0000-0004"),
            vec![SensitivityReason::BankCard]
        );
        assert!(detect_sensitive("4111 1111 1111 1112").is_empty());
        // OTP/коды.
        assert_eq!(detect_sensitive("123456"), vec![SensitivityReason::OtpCode]);
        assert_eq!(
            detect_sensitive("Ваш код: 4821"),
            vec![SensitivityReason::OtpCode]
        );
        assert_eq!(
            detect_sensitive("code=778899"),
            vec![SensitivityReason::OtpCode]
        );
        // Год/обычные числа — не код без ключевого слова.
        assert!(detect_sensitive("2026").is_empty());
        // Обычный текст.
        assert!(detect_sensitive("Просто заметка о встрече в 15:00").is_empty());
        // Комбинация причин.
        let all = detect_sensitive("password=4111111111111111, код 123456");
        assert!(all.contains(&SensitivityReason::Password));
        assert!(all.contains(&SensitivityReason::BankCard));
        assert!(all.contains(&SensitivityReason::OtpCode));
    }

    #[test]
    fn sensitive_copy_is_blocked_and_wiped_after_30s() {
        let mut cb = ContinuityClipboard::new(key(7));
        let outcome = cb.copy(text("password=hunter2"), 1_000).unwrap();
        assert!(!outcome.accepted_for_sync);
        assert!(!outcome.in_history);
        assert_eq!(outcome.kind, ClipboardKind::Text);
        assert!(outcome.sensitivity.contains(&SensitivityReason::Password));
        assert_eq!(outcome.wipe_scheduled_at_sec, Some(1_030));
        assert_eq!(cb.wipe_pending_until(), Some(1_030));
        assert_eq!(cb.history_len(), 0);
        // До 30 секунд буфер не трогаем.
        assert!(cb.tick(1_029).is_empty());
        assert_eq!(cb.total_wipes(), 0);
        // Ровно через 30 секунд — затирание.
        assert_eq!(cb.tick(1_030), vec![ClipboardAction::ClearSystemClipboard]);
        assert_eq!(cb.wipe_pending_until(), None);
        assert_eq!(cb.total_wipes(), 1);
        // Повторный tick ничего не делает.
        assert!(cb.tick(1_040).is_empty());

        // Карта и OTP тоже блокируются.
        let card = cb.copy(text("4111 1111 1111 1111"), 2_000).unwrap();
        assert!(!card.accepted_for_sync);
        assert!(card.sensitivity.contains(&SensitivityReason::BankCard));
        assert_eq!(cb.wipe_pending_until(), Some(2_030));

        // Новая безопасная копия отменяет отложенное затирание старого.
        let safe = cb.copy(text("обычный текст"), 2_010).unwrap();
        assert!(safe.accepted_for_sync);
        assert!(safe.in_history);
        assert_eq!(cb.wipe_pending_until(), None);
        assert!(cb.tick(2_100).is_empty());
        assert_eq!(cb.history_len(), 1);
    }

    #[test]
    fn history_limit_200_and_encrypted_roundtrip() {
        let k = key(0x42);
        let mut cb = ContinuityClipboard::new(k);
        for i in 0..205 {
            let outcome = cb
                .copy(text(&format!("секретный текст номер {i}")), 100 + i)
                .unwrap();
            assert!(outcome.accepted_for_sync);
        }
        assert_eq!(cb.history_len(), HISTORY_LIMIT);
        assert_eq!(HISTORY_LIMIT, 200);
        let entries = cb.entries();
        assert_eq!(entries.len(), 200);
        // Остались последние 200 (id 6..=205).
        assert_eq!(entries[0].id, 6);
        assert_eq!(entries[0].content, text("секретный текст номер 5"));
        assert_eq!(entries[199].id, 205);
        assert_eq!(entries[199].content, text("секретный текст номер 204"));

        // Зашифрованный снимок не содержит открытого текста и расшифровывается ключом.
        let blob = cb.encrypted_blob().to_vec();
        assert!(!blob.is_empty());
        assert!(!blob.windows(10).any(|w| w == "секретный".as_bytes()));
        let restored = ContinuityClipboard::decrypt_history(&k, &blob).unwrap();
        assert_eq!(restored, entries);
        // Неверный ключ / порча / мусор.
        assert!(matches!(
            ContinuityClipboard::decrypt_history(&key(0x43), &blob),
            Err(ProError::Crypto)
        ));
        let mut tampered = blob.clone();
        let last = tampered.len() - 1;
        tampered[last] ^= 0x01;
        assert!(matches!(
            ContinuityClipboard::decrypt_history(&k, &tampered),
            Err(ProError::Crypto)
        ));
        assert!(matches!(
            ContinuityClipboard::decrypt_history(&k, &[1, 2, 3]),
            Err(ProError::Crypto)
        ));
        assert!(ContinuityClipboard::decrypt_history(&k, &[])
            .unwrap()
            .is_empty());
    }

    #[test]
    fn history_types_and_validation() {
        let mut cb = ContinuityClipboard::new(key(9));
        // Ссылка.
        let link = cb
            .copy(ClipboardContent::Link("https://example.com".into()), 10)
            .unwrap();
        assert!(link.accepted_for_sync);
        assert_eq!(link.kind, ClipboardKind::Link);
        // Таблица.
        let table = ClipboardContent::Table(vec![
            vec!["Имя".into(), "Сумма".into()],
            vec!["Анна".into(), "100".into()],
        ]);
        assert!(cb.copy(table, 11).unwrap().accepted_for_sync);
        // Скриншот.
        let shot = ClipboardContent::Screenshot {
            width: 1920,
            height: 1080,
            digest_hex: "ab".repeat(32),
        };
        let outcome = cb.copy(shot, 12).unwrap();
        assert!(outcome.accepted_for_sync);
        assert_eq!(outcome.kind, ClipboardKind::Screenshot);
        assert_eq!(cb.history_len(), 3);
        // История расшифровывается со всеми типами.
        let restored = ContinuityClipboard::decrypt_history(&key(9), cb.encrypted_blob()).unwrap();
        assert_eq!(restored.len(), 3);
        assert_eq!(restored[1].content.kind(), ClipboardKind::Table);
        assert_eq!(restored[2].content.kind(), ClipboardKind::Screenshot);

        // Невалидные данные.
        assert!(cb.copy(text(""), 13).is_err());
        assert!(cb
            .copy(ClipboardContent::Link("ftp://bad".into()), 13)
            .is_err());
        assert!(cb.copy(ClipboardContent::Table(vec![]), 13).is_err());
        assert!(cb
            .copy(
                ClipboardContent::Table(vec![vec!["a".into()], vec!["a".into(), "b".into()]]),
                13
            )
            .is_err());
        assert!(cb
            .copy(
                ClipboardContent::Screenshot {
                    width: 0,
                    height: 10,
                    digest_hex: "ab".repeat(32),
                },
                13
            )
            .is_err());
        assert!(cb
            .copy(
                ClipboardContent::Screenshot {
                    width: 10,
                    height: 10,
                    digest_hex: "zz".repeat(32),
                },
                13
            )
            .is_err());
        // Чувствительная таблица (карта в ячейке) блокируется.
        let sensitive_table =
            ClipboardContent::Table(vec![vec!["карта".into(), "4111 1111 1111 1111".into()]]);
        let outcome = cb.copy(sensitive_table, 14).unwrap();
        assert!(!outcome.accepted_for_sync);
        assert!(!outcome.in_history);
        assert_eq!(cb.history_len(), 3);
    }
}
