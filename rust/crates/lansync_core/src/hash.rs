//! BLAKE3: байты, потоковое чтение, файл, проверка целостности.

use std::fs::File;
use std::io::Read;
use std::path::Path;

use crate::CoreError;

/// Длина BLAKE3-хеша в байтах.
pub const HASH_LEN: usize = 32;

/// BLAKE3-хеш среза байтов.
pub fn blake3_hash(data: &[u8]) -> [u8; HASH_LEN] {
    *blake3::hash(data).as_bytes()
}

/// BLAKE3-хеш в нижнем hex-представлении (64 символа).
pub fn blake3_hex(data: &[u8]) -> String {
    blake3::hash(data).to_hex().to_string()
}

/// Потоковый BLAKE3-хеш из любого `Read` (буфер 64 КиБ, память O(1)).
pub fn blake3_hash_reader<R: Read>(reader: &mut R) -> Result<[u8; HASH_LEN], CoreError> {
    let mut hasher = blake3::Hasher::new();
    let mut buf = [0u8; 64 * 1024];
    loop {
        let n = reader.read(&mut buf)?;
        if n == 0 {
            break;
        }
        hasher.update(&buf[..n]);
    }
    Ok(*hasher.finalize().as_bytes())
}

/// BLAKE3-хеш файла потоково (файл не читается целиком в память).
pub fn blake3_hash_file(path: &Path) -> Result<[u8; HASH_LEN], CoreError> {
    let mut file = File::open(path)?;
    blake3_hash_reader(&mut file)
}

/// Сравнение байтов за постоянное время (без раннего выхода при различии).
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

/// Проверка BLAKE3-хеша данных сравнением за постоянное время.
pub fn verify_hash(data: &[u8], expected: &[u8; HASH_LEN]) -> bool {
    constant_time_eq(&blake3_hash(data), expected)
}

/// Разбор 64-символьного hex-хеша (верхний и нижний регистр допускаются).
pub fn parse_hash_hex(input: &str) -> Result<[u8; HASH_LEN], CoreError> {
    let bytes = input.as_bytes();
    if bytes.len() != HASH_LEN * 2 {
        return Err(CoreError::InvalidHash(format!(
            "ожидалось 64 hex-символа, получено {}",
            bytes.len()
        )));
    }
    let mut out = [0u8; HASH_LEN];
    for (i, slot) in out.iter_mut().enumerate() {
        let hi = hex_nibble(bytes[2 * i])
            .ok_or_else(|| CoreError::InvalidHash("недопустимый hex-символ".to_string()))?;
        let lo = hex_nibble(bytes[2 * i + 1])
            .ok_or_else(|| CoreError::InvalidHash("недопустимый hex-символ".to_string()))?;
        *slot = (hi << 4) | lo;
    }
    Ok(out)
}

fn hex_nibble(b: u8) -> Option<u8> {
    match b {
        b'0'..=b'9' => Some(b - b'0'),
        b'a'..=b'f' => Some(b - b'a' + 10),
        b'A'..=b'F' => Some(b - b'A' + 10),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    #[test]
    fn official_vectors() {
        assert_eq!(
            blake3_hex(b""),
            "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"
        );
        assert_eq!(
            blake3_hex(b"abc"),
            "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85"
        );
        assert_eq!(
            blake3_hex(b"The quick brown fox jumps over the lazy dog"),
            "2f1514181aadccd913abd94cfa592701a5686ab23f8df1dff1b74710febc6d4a"
        );
    }

    #[test]
    fn streaming_matches_one_shot() {
        let data: Vec<u8> = (0..300_000u32)
            .map(|i| (i.wrapping_mul(31) % 251) as u8)
            .collect();
        let direct = blake3_hash(&data);
        let mut cursor = Cursor::new(&data);
        let streamed = blake3_hash_reader(&mut cursor).expect("read");
        assert_eq!(direct, streamed);
    }

    #[test]
    fn file_hash_matches_and_missing_file_errors() {
        let dir = std::env::temp_dir();
        let path = dir.join(format!("lansync_core_hash_{}.bin", std::process::id()));
        let data = vec![0xABu8; 70_000];
        std::fs::write(&path, &data).expect("write");
        let hash = blake3_hash_file(&path).expect("hash file");
        assert_eq!(hash, blake3_hash(&data));
        std::fs::remove_file(&path).ok();

        let missing = dir.join(format!("lansync_core_missing_{}.bin", std::process::id()));
        assert!(matches!(blake3_hash_file(&missing), Err(CoreError::Io(_))));
    }

    #[test]
    fn verify_hash_detects_mismatch() {
        let data = b"payload";
        let mut expected = blake3_hash(data);
        assert!(verify_hash(data, &expected));
        assert!(!verify_hash(b"payloae", &expected));
        expected[0] ^= 1;
        assert!(!verify_hash(data, &expected));
    }

    #[test]
    fn parse_hex_roundtrip_and_errors() {
        let data = b"hex-roundtrip";
        let hex = blake3_hex(data);
        let parsed = parse_hash_hex(&hex).expect("parse");
        assert_eq!(parsed, blake3_hash(data));
        let upper = parse_hash_hex(&hex.to_uppercase()).expect("parse upper");
        assert_eq!(upper, parsed);

        assert!(matches!(
            parse_hash_hex("zz"),
            Err(CoreError::InvalidHash(_))
        ));
        let invalid = "g".repeat(64);
        assert!(matches!(
            parse_hash_hex(&invalid),
            Err(CoreError::InvalidHash(_))
        ));
        assert!(matches!(
            parse_hash_hex(&hex[..63]),
            Err(CoreError::InvalidHash(_))
        ));
    }

    #[test]
    fn constant_time_eq_basics() {
        assert!(constant_time_eq(b"", b""));
        assert!(constant_time_eq(b"abcd", b"abcd"));
        assert!(!constant_time_eq(b"abcd", b"abce"));
        assert!(!constant_time_eq(b"abcd", b"abc"));
    }
}
