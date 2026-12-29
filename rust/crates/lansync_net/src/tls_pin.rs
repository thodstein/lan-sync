//! TLS SHA-256 pinning: разбор отпечатков (hex/base64), сравнение за
//! постоянное время и проверка сертификата.

use sha2::{Digest, Sha256};

use crate::NetError;

/// Длина SHA-256 отпечатка в байтах.
pub const FINGERPRINT_LEN: usize = 32;

/// SHA-256 отпечаток сертификата (DER).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TlsFingerprint([u8; FINGERPRINT_LEN]);

impl TlsFingerprint {
    pub fn from_bytes(bytes: [u8; FINGERPRINT_LEN]) -> Self {
        Self(bytes)
    }

    /// Вычислить SHA-256 отпечаток из DER-сертификата.
    pub fn from_cert_der(cert_der: &[u8]) -> Self {
        let digest = Sha256::digest(cert_der);
        let mut out = [0u8; FINGERPRINT_LEN];
        out.copy_from_slice(&digest);
        Self(out)
    }

    pub fn as_bytes(&self) -> &[u8; FINGERPRINT_LEN] {
        &self.0
    }

    /// Hex в нижнем регистре (64 символа).
    pub fn to_hex(&self) -> String {
        let mut s = String::with_capacity(64);
        for b in self.0 {
            s.push_str(&format!("{b:02x}"));
        }
        s
    }

    /// Стандартный base64 с паддингом (как в `SHA256:<base64>` pin SPKI).
    pub fn to_base64(&self) -> String {
        base64_encode(&self.0)
    }

    /// Разобрать отпечаток в форматах:
    /// * hex (64 символа, допускаются `:`-разделители и верхний регистр);
    /// * `sha256:<base64>` / `SHA256/<base64>`;
    /// * «голый» base64/base64url (с паддингом или без).
    pub fn parse(input: &str) -> Result<Self, NetError> {
        let trimmed = input.trim();
        if trimmed.is_empty() {
            return Err(NetError::InvalidFingerprint("пустая строка".into()));
        }
        // Префикс sha256: / sha256/ (без учёта регистра). Сравниваем байты,
        // чтобы не срезать строку по не-ASCII границе.
        let prefix = trimmed.as_bytes().get(..7);
        let has_prefix = prefix.is_some_and(|p| p.eq_ignore_ascii_case(b"sha256:"))
            || prefix.is_some_and(|p| p.eq_ignore_ascii_case(b"sha256/"));
        if !has_prefix {
            // Hex с двоеточиями и без.
            let hex_candidate: String = trimmed.chars().filter(|c| *c != ':').collect();
            if hex_candidate.len() == FINGERPRINT_LEN * 2
                && hex_candidate.bytes().all(|b| b.is_ascii_hexdigit())
            {
                return decode_hex(&hex_candidate);
            }
            if trimmed.contains(':') {
                // Не hex с разделителями и содержит ':' — это не base64.
                return Err(NetError::InvalidFingerprint(
                    "некорректный hex-отпечаток".into(),
                ));
            }
        }
        let b64_part = if has_prefix { &trimmed[7..] } else { trimmed };
        let bytes = base64_decode(b64_part)?;
        if bytes.len() != FINGERPRINT_LEN {
            return Err(NetError::InvalidFingerprint(format!(
                "ожидалось 32 байта, декодировано {}",
                bytes.len()
            )));
        }
        let mut out = [0u8; FINGERPRINT_LEN];
        out.copy_from_slice(&bytes);
        Ok(Self(out))
    }
}

fn decode_hex(hex: &str) -> Result<TlsFingerprint, NetError> {
    let bytes = hex.as_bytes();
    let mut out = [0u8; FINGERPRINT_LEN];
    for (i, slot) in out.iter_mut().enumerate() {
        let hi = (bytes[2 * i] as char).to_digit(16);
        let lo = (bytes[2 * i + 1] as char).to_digit(16);
        match (hi, lo) {
            (Some(h), Some(l)) => *slot = ((h << 4) | l) as u8,
            _ => {
                return Err(NetError::InvalidFingerprint(
                    "некорректный hex-символ".into(),
                ))
            }
        }
    }
    Ok(TlsFingerprint(out))
}

/// Сравнение байтов за постоянное время.
pub fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Проверить, что SHA-256(DER) сертификата совпадает с закреплённым отпечатком.
pub fn verify_pinned_certificate(pinned: &TlsFingerprint, cert_der: &[u8]) -> bool {
    let actual = TlsFingerprint::from_cert_der(cert_der);
    constant_time_eq(pinned.as_bytes(), actual.as_bytes())
}

fn base64_encode(data: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(data.len().div_ceil(3) * 4);
    for chunk in data.chunks(3) {
        let b0 = chunk[0] as u32;
        let b1 = if chunk.len() > 1 { chunk[1] as u32 } else { 0 };
        let b2 = if chunk.len() > 2 { chunk[2] as u32 } else { 0 };
        let triple = (b0 << 16) | (b1 << 8) | b2;
        out.push(ALPHABET[((triple >> 18) & 0x3F) as usize] as char);
        out.push(ALPHABET[((triple >> 12) & 0x3F) as usize] as char);
        if chunk.len() > 1 {
            out.push(ALPHABET[((triple >> 6) & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
        if chunk.len() > 2 {
            out.push(ALPHABET[(triple & 0x3F) as usize] as char);
        } else {
            out.push('=');
        }
    }
    out
}

fn base64_decode(input: &str) -> Result<Vec<u8>, NetError> {
    let cleaned: String = input.chars().filter(|c| !c.is_ascii_whitespace()).collect();
    if cleaned.is_empty() {
        return Err(NetError::InvalidFingerprint("пустой base64".into()));
    }
    let trimmed = cleaned.trim_end_matches('=');
    let padding = cleaned.len() - trimmed.len();
    if padding > 2 {
        return Err(NetError::InvalidFingerprint("лишний padding".into()));
    }
    if cleaned.len() % 4 == 1 {
        return Err(NetError::InvalidFingerprint(
            "некорректная длина base64".into(),
        ));
    }
    if padding > 0 && cleaned.len() % 4 != 0 {
        return Err(NetError::InvalidFingerprint(
            "padding при неполном блоке base64".into(),
        ));
    }
    let mut out = Vec::with_capacity(trimmed.len() * 3 / 4);
    let mut acc: u32 = 0;
    let mut bits = 0u32;
    for c in trimmed.chars() {
        let value = match c {
            'A'..='Z' => c as u32 - 'A' as u32,
            'a'..='z' => c as u32 - 'a' as u32 + 26,
            '0'..='9' => c as u32 - '0' as u32 + 52,
            '+' | '-' => 62,
            '/' | '_' => 63,
            other => {
                return Err(NetError::InvalidFingerprint(format!(
                    "недопустимый символ base64: {other:?}"
                )))
            }
        };
        acc = (acc << 6) | value;
        bits += 6;
        if bits >= 8 {
            bits -= 8;
            out.push(((acc >> bits) & 0xFF) as u8);
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parse_hex_variants() {
        let fp = TlsFingerprint::from_bytes([0xAB; 32]);
        let hex = fp.to_hex();
        assert_eq!(hex.len(), 64);
        assert_eq!(TlsFingerprint::parse(&hex).unwrap(), fp);
        assert_eq!(TlsFingerprint::parse(&hex.to_uppercase()).unwrap(), fp);
        let colon = (0..32).map(|_| "AB").collect::<Vec<_>>().join(":");
        assert_eq!(TlsFingerprint::parse(&colon).unwrap(), fp);
        let spaced = format!("  {}  ", hex.to_uppercase());
        assert_eq!(TlsFingerprint::parse(&spaced).unwrap(), fp);
    }

    #[test]
    fn parse_base64_variants_and_roundtrip() {
        let fp = TlsFingerprint::from_bytes([0x5A; 32]);
        let b64 = fp.to_base64();
        assert_eq!(TlsFingerprint::parse(&b64).unwrap(), fp);
        assert_eq!(TlsFingerprint::parse(&format!("sha256:{b64}")).unwrap(), fp);
        assert_eq!(TlsFingerprint::parse(&format!("SHA256/{b64}")).unwrap(), fp);
        assert_eq!(
            TlsFingerprint::parse(b64.trim_end_matches('=')).unwrap(),
            fp
        );
        // base64url-алфавит.
        let fp2 = TlsFingerprint::from_bytes([0xFB; 32]);
        let url = fp2.to_base64().replace('+', "-").replace('/', "_");
        assert_eq!(TlsFingerprint::parse(&url).unwrap(), fp2);
    }

    #[test]
    fn parse_rejects_invalid() {
        for bad in [
            "",
            "   ",
            "abc",
            &"a".repeat(63),
            &"g".repeat(64),
            "sha256:not-base64!!!",
            "sha256:AAAA",
            "aa:bb:cc",
            "!!!!",
        ] {
            assert!(
                matches!(
                    TlsFingerprint::parse(bad),
                    Err(NetError::InvalidFingerprint(_))
                ),
                "должно отклоняться: {bad:?}"
            );
        }
    }

    #[test]
    fn certificate_pinning_works() {
        let cert = b"der-encoded-certificate-bytes";
        let fp = TlsFingerprint::from_cert_der(cert);
        assert!(verify_pinned_certificate(&fp, cert));
        assert!(!verify_pinned_certificate(&fp, b"other-cert"));
        let parsed = TlsFingerprint::parse(&fp.to_hex()).unwrap();
        assert!(verify_pinned_certificate(&parsed, cert));
    }

    #[test]
    fn known_sha256_of_abc() {
        // SHA-256("abc") = ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad
        let fp = TlsFingerprint::from_cert_der(b"abc");
        assert_eq!(
            fp.to_hex(),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        );
    }

    #[test]
    fn constant_time_eq_basics() {
        assert!(constant_time_eq(b"", b""));
        assert!(constant_time_eq(&[1, 2, 3], &[1, 2, 3]));
        assert!(!constant_time_eq(&[1, 2, 3], &[1, 2, 4]));
        assert!(!constant_time_eq(&[1, 2], &[1, 2, 3]));
    }
}
