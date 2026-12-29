//! HKDF-SHA256 вывод ключей `k_media`, `k_index`, `k_control`, `k_ai_vault`
//! из мастер-секрета с domain separation.

use hkdf::Hkdf;
use sha2::Sha256;

use crate::mnemonic::mnemonic_to_seed;
use crate::TgError;

/// Длина одного доменного ключа.
pub const KEY_LEN: usize = 32;
/// Соль HKDF (домен приложения).
pub const KEY_DOMAIN_SALT: &[u8] = b"lansync-tg-v1";
/// Info-метки для domain separation.
pub const INFO_MEDIA: &[u8] = b"lansync-tg-v1/k_media";
pub const INFO_INDEX: &[u8] = b"lansync-tg-v1/k_index";
pub const INFO_CONTROL: &[u8] = b"lansync-tg-v1/k_control";
pub const INFO_AI_VAULT: &[u8] = b"lansync-tg-v1/k_ai_vault";

/// Набор доменных ключей Telegram-моста.
#[derive(Clone, PartialEq, Eq)]
pub struct KeyRing {
    pub k_media: [u8; KEY_LEN],
    pub k_index: [u8; KEY_LEN],
    pub k_control: [u8; KEY_LEN],
    pub k_ai_vault: [u8; KEY_LEN],
}

impl std::fmt::Debug for KeyRing {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        // Ключи не должны попадать в логи.
        f.debug_struct("KeyRing").finish_non_exhaustive()
    }
}

impl KeyRing {
    /// Затереть ключевой материал (best-effort, без unsafe).
    pub fn zeroize(&mut self) {
        self.k_media.fill(0);
        self.k_index.fill(0);
        self.k_control.fill(0);
        self.k_ai_vault.fill(0);
    }

    /// Все четыре ключа должны быть различны (инвариант domain separation).
    pub fn all_distinct(&self) -> bool {
        self.k_media != self.k_index
            && self.k_media != self.k_control
            && self.k_media != self.k_ai_vault
            && self.k_index != self.k_control
            && self.k_index != self.k_ai_vault
            && self.k_control != self.k_ai_vault
    }
}

/// Вывести один подключ длины `len` из мастер-секрета и info-метки.
pub fn derive_subkey(master_secret: &[u8], info: &[u8], len: usize) -> Result<Vec<u8>, TgError> {
    if master_secret.is_empty() {
        return Err(TgError::InvalidKey("пустой мастер-секрет"));
    }
    if len == 0 || len > 255 * 32 {
        return Err(TgError::InvalidKey("недопустимая длина подключа"));
    }
    let hkdf = Hkdf::<Sha256>::new(Some(KEY_DOMAIN_SALT), master_secret);
    let mut out = vec![0u8; len];
    hkdf.expand(info, &mut out)
        .map_err(|_| TgError::InvalidKey("ошибка HKDF expand"))?;
    Ok(out)
}

fn derive_fixed(master_secret: &[u8], info: &[u8]) -> Result<[u8; KEY_LEN], TgError> {
    if master_secret.is_empty() {
        return Err(TgError::InvalidKey("пустой мастер-секрет"));
    }
    let hkdf = Hkdf::<Sha256>::new(Some(KEY_DOMAIN_SALT), master_secret);
    let mut out = [0u8; KEY_LEN];
    hkdf.expand(info, &mut out)
        .map_err(|_| TgError::InvalidKey("ошибка HKDF expand"))?;
    Ok(out)
}

/// Вывести `KeyRing` из мастер-секрета (32 байта или BIP-39 seed).
pub fn derive_keyring(master_secret: &[u8]) -> Result<KeyRing, TgError> {
    Ok(KeyRing {
        k_media: derive_fixed(master_secret, INFO_MEDIA)?,
        k_index: derive_fixed(master_secret, INFO_INDEX)?,
        k_control: derive_fixed(master_secret, INFO_CONTROL)?,
        k_ai_vault: derive_fixed(master_secret, INFO_AI_VAULT)?,
    })
}

/// BIP-39 мнемоника (+ passphrase) → seed → `KeyRing`.
///
/// В качестве IKM используется весь 64-байтовый BIP-39 seed.
pub fn derive_keys_from_mnemonic(phrase: &str, passphrase: &str) -> Result<KeyRing, TgError> {
    let seed = mnemonic_to_seed(phrase, passphrase)?;
    derive_keyring(&seed)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(bytes: &[u8]) -> String {
        bytes.iter().map(|b| format!("{b:02x}")).collect()
    }

    #[test]
    fn rfc5869_test_case_1_hkdf_sha256() {
        // RFC 5869, Appendix A.1 (проверка библиотеки HKDF-SHA256).
        let ikm = [0x0bu8; 22];
        let salt: Vec<u8> = (0x00u8..=0x0c).collect();
        let info: Vec<u8> = (0xf0u8..=0xf9).collect();
        let hkdf = Hkdf::<Sha256>::new(Some(&salt), &ikm);
        let mut okm = [0u8; 42];
        hkdf.expand(&info, &mut okm).unwrap();
        assert_eq!(
            hex(&okm),
            "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865"
        );
    }

    #[test]
    fn keyring_is_deterministic_and_domain_separated() {
        let master = [0x42u8; 32];
        let a = derive_keyring(&master).unwrap();
        let b = derive_keyring(&master).unwrap();
        assert_eq!(a, b);
        assert!(a.all_distinct(), "все 4 ключа должны различаться");
        assert_ne!(a.k_media, a.k_index);
        assert_ne!(a.k_media, a.k_control);
        assert_ne!(a.k_media, a.k_ai_vault);
        assert_ne!(a.k_index, a.k_control);
        assert_ne!(a.k_index, a.k_ai_vault);
        assert_ne!(a.k_control, a.k_ai_vault);
        assert!(!format!("{a:?}").contains("66"));
    }

    #[test]
    fn different_master_secret_gives_different_keys() {
        let a = derive_keyring(&[1u8; 32]).unwrap();
        let b = derive_keyring(&[2u8; 32]).unwrap();
        assert_ne!(a.k_media, b.k_media);
        assert_ne!(a.k_index, b.k_index);
        assert_ne!(a.k_control, b.k_control);
        assert_ne!(a.k_ai_vault, b.k_ai_vault);
    }

    #[test]
    fn subkey_domain_separation_and_validation() {
        let master = [7u8; 32];
        let x = derive_subkey(&master, b"domain/x", 32).unwrap();
        let y = derive_subkey(&master, b"domain/y", 32).unwrap();
        assert_eq!(x.len(), 32);
        assert_ne!(x, y);
        assert_eq!(derive_subkey(&master, b"domain/x", 64).unwrap().len(), 64);
        assert!(derive_subkey(&[], b"x", 32).is_err());
        assert!(derive_subkey(&master, b"x", 0).is_err());
        assert!(derive_subkey(&master, b"x", 255 * 32 + 1).is_err());
    }

    #[test]
    fn mnemonic_to_keyring_matches_seed_derivation() {
        let phrase = "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
        let ring = derive_keys_from_mnemonic(phrase, "TREZOR").unwrap();
        let seed = mnemonic_to_seed(phrase, "TREZOR").unwrap();
        let direct = derive_keyring(&seed).unwrap();
        assert_eq!(ring, direct);
        let other = derive_keys_from_mnemonic(phrase, "other").unwrap();
        assert_ne!(ring.k_media, other.k_media);
    }

    #[test]
    fn zeroize_clears_key_material() {
        let mut ring = derive_keyring(&[9u8; 32]).unwrap();
        ring.zeroize();
        assert_eq!(
            ring,
            KeyRing {
                k_media: [0; 32],
                k_index: [0; 32],
                k_control: [0; 32],
                k_ai_vault: [0; 32],
            }
        );
    }
}
