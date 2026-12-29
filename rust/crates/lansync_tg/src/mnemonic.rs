//! BIP-39: генерация/валидация мнемоники (12/24 слова) и PBKDF2-HMAC-SHA512
//! seed.

use bip39::Mnemonic;
use rand::rngs::OsRng;
use rand::RngCore;

use crate::TgError;

/// Длина BIP-39 seed в байтах.
pub const BIP39_SEED_LEN: usize = 64;

/// Поддерживаемые длины мнемоники.
pub const ALLOWED_WORD_COUNTS: [usize; 2] = [12, 24];

/// Длина энтропии для числа слов (12 → 16 байт, 24 → 32 байта).
pub fn entropy_for_words(words: usize) -> Result<usize, TgError> {
    match words {
        12 => Ok(16),
        24 => Ok(32),
        other => Err(TgError::Bip39(format!(
            "поддерживаются 12 или 24 слова, получено {other}"
        ))),
    }
}

/// Построить мнемонику из энтропии (16 или 32 байта, можно с запасом
/// контрольной суммы — библиотека проверяет длину).
pub fn mnemonic_from_entropy(entropy: &[u8]) -> Result<String, TgError> {
    if !matches!(entropy.len(), 16 | 20 | 24 | 28 | 32) {
        return Err(TgError::Bip39(format!(
            "недопустимая длина энтропии {} (ожидается 16/20/24/28/32)",
            entropy.len()
        )));
    }
    let mnemonic = Mnemonic::from_entropy(entropy).map_err(|e| TgError::Bip39(e.to_string()))?;
    Ok(mnemonic.to_string())
}

/// Сгенерировать мнемонику на 12 или 24 слова из `OsRng`.
pub fn generate_mnemonic(words: usize) -> Result<String, TgError> {
    let entropy_len = entropy_for_words(words)?;
    let mut entropy = vec![0u8; entropy_len];
    OsRng.fill_bytes(&mut entropy);
    let result = mnemonic_from_entropy(&entropy);
    // Затираем энтропию в памяти лучшим доступным способом без unsafe.
    entropy.fill(0);
    result
}

/// Проверить мнемонику (словарь, контрольная сумма, 12/24 слова).
pub fn validate_mnemonic(phrase: &str) -> Result<(), TgError> {
    let normalized = phrase.split_whitespace().collect::<Vec<_>>().join(" ");
    let mnemonic = Mnemonic::parse(&normalized).map_err(|e| TgError::Bip39(e.to_string()))?;
    let words = mnemonic.word_count();
    if !ALLOWED_WORD_COUNTS.contains(&words) {
        return Err(TgError::Bip39(format!(
            "ожидалось 12 или 24 слова, получено {words}"
        )));
    }
    Ok(())
}

/// BIP-39 seed: PBKDF2-HMAC-SHA512 (2048 итераций, salt = "mnemonic" + passphrase).
pub fn mnemonic_to_seed(phrase: &str, passphrase: &str) -> Result<[u8; BIP39_SEED_LEN], TgError> {
    validate_mnemonic(phrase)?;
    let normalized = phrase.split_whitespace().collect::<Vec<_>>().join(" ");
    let mnemonic = Mnemonic::parse(&normalized).map_err(|e| TgError::Bip39(e.to_string()))?;
    Ok(mnemonic.to_seed(passphrase))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn entropy_lengths() {
        assert_eq!(entropy_for_words(12).unwrap(), 16);
        assert_eq!(entropy_for_words(24).unwrap(), 32);
        assert!(entropy_for_words(15).is_err());
        assert!(entropy_for_words(0).is_err());
    }

    #[test]
    fn deterministic_mnemonic_from_known_entropy() {
        // Официальный вектор BIP-39: 16 нулевых байт → 12 слов "abandon ... about".
        let entropy = [0u8; 16];
        let phrase = mnemonic_from_entropy(&entropy).unwrap();
        assert_eq!(
            phrase,
            "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about"
        );
        assert_eq!(phrase.split_whitespace().count(), 12);
        validate_mnemonic(&phrase).unwrap();

        // 32 нулевых байта → 24 слова (23 abandon + art).
        let phrase24 = mnemonic_from_entropy(&[0u8; 32]).unwrap();
        assert_eq!(phrase24.split_whitespace().count(), 24);
        assert!(phrase24.ends_with("art"));
        validate_mnemonic(&phrase24).unwrap();
    }

    #[test]
    fn generation_produces_valid_unique_phrases() {
        let p12 = generate_mnemonic(12).unwrap();
        let p24 = generate_mnemonic(24).unwrap();
        assert_eq!(p12.split_whitespace().count(), 12);
        assert_eq!(p24.split_whitespace().count(), 24);
        validate_mnemonic(&p12).unwrap();
        validate_mnemonic(&p24).unwrap();
        assert_ne!(p12, p24);
        assert_ne!(generate_mnemonic(12).unwrap(), p12);
        assert!(generate_mnemonic(15).is_err());
    }

    #[test]
    fn validation_rejects_bad_phrases() {
        assert!(validate_mnemonic("").is_err());
        assert!(validate_mnemonic("abandon abandon abandon").is_err());
        // Неверная контрольная сумма: 12 × "abandon" (без "about").
        let bad_checksum = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon";
        assert!(validate_mnemonic(bad_checksum).is_err());
        // Неизвестные слова.
        assert!(validate_mnemonic("notaword ".repeat(12).trim()).is_err());
        // 15 слов — не 12/24 (даже если валидный BIP-39).
        let fifteen = mnemonic_from_entropy(&[0u8; 20]).unwrap();
        assert_eq!(fifteen.split_whitespace().count(), 15);
        assert!(validate_mnemonic(&fifteen).is_err());
        assert!(mnemonic_from_entropy(&[0u8; 15]).is_err());
    }

    #[test]
    fn official_bip39_seed_vector() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        let seed = mnemonic_to_seed(phrase, "TREZOR").unwrap();
        let expected_hex = "c55257c360c07c72029aebc1b53c05ed0362ada38ead3e3e9efa3708e53495531f09a6987599d18264c1e1c92f2cf141630c7a3c4ab7c81b2f001698e7463b04";
        let actual_hex: String = seed.iter().map(|b| format!("{b:02x}")).collect();
        assert_eq!(actual_hex, expected_hex);

        // Пустая passphrase даёт детерминированный, но другой seed.
        let seed_empty = mnemonic_to_seed(phrase, "").unwrap();
        assert_ne!(seed_empty, seed);
        // Нормализация пробелов.
        let spaced = format!("  {phrase}  ");
        assert_eq!(mnemonic_to_seed(&spaced, "TREZOR").unwrap(), seed);
        assert!(mnemonic_to_seed("not a mnemonic", "").is_err());
    }
}
