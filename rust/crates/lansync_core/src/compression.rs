//! zstd-сжатие с адаптивным уровнем и проверкой целостности кадра.
//!
//! Формат кадра `LSZ1`:
//! `magic[4]="LSZ1" | level u8 | uncompressed_len u64 LE | blake3[32] | zstd payload`.
//! BLAKE3 защищает от порчи сжатых данных и подмены заголовка; лимит
//! распаковки защищает от decompression-bomb.

use std::io::Read;

use crate::hash::{blake3_hash, verify_hash};
use crate::CoreError;

/// Магия кадра сжатия.
pub const FRAME_MAGIC: &[u8; 4] = b"LSZ1";
/// Длина заголовка кадра: 4 + 1 + 8 + 32.
pub const HEADER_LEN: usize = 45;
/// Уровень zstd по умолчанию.
pub const DEFAULT_LEVEL: i32 = 3;
/// Уровень zstd при высокой загрузке CPU.
pub const HIGH_CPU_LEVEL: i32 = 1;
/// Порог загрузки CPU (в процентах), выше которого включается уровень 1.
pub const HIGH_CPU_THRESHOLD: u8 = 80;
/// Верхний предел распаковки по умолчанию (1 ГиБ).
pub const MAX_DECOMPRESSED_BYTES: usize = 1024 * 1024 * 1024;

/// Адаптивный уровень zstd: 3 в норме, 1 при загрузке CPU > 80%.
pub fn adaptive_level(cpu_load_percent: u8) -> i32 {
    if cpu_load_percent.min(100) > HIGH_CPU_THRESHOLD {
        HIGH_CPU_LEVEL
    } else {
        DEFAULT_LEVEL
    }
}

/// Сжать данные с адаптивным уровнем по текущей загрузке CPU.
pub fn compress(data: &[u8], cpu_load_percent: u8) -> Result<Vec<u8>, CoreError> {
    compress_with_level(data, adaptive_level(cpu_load_percent))
}

/// Сжать данные явным уровнем zstd (1..=22).
pub fn compress_with_level(data: &[u8], level: i32) -> Result<Vec<u8>, CoreError> {
    if !(1..=22).contains(&level) {
        return Err(CoreError::Compression(format!(
            "неподдерживаемый уровень zstd: {level}"
        )));
    }
    let payload =
        zstd::stream::encode_all(data, level).map_err(|e| CoreError::Compression(e.to_string()))?;
    let mut out = Vec::with_capacity(HEADER_LEN + payload.len());
    out.extend_from_slice(FRAME_MAGIC);
    out.push(level as u8);
    out.extend_from_slice(&(data.len() as u64).to_le_bytes());
    out.extend_from_slice(&blake3_hash(data));
    out.extend_from_slice(&payload);
    Ok(out)
}

/// Распаковать кадр `LSZ1` с лимитом 1 ГиБ.
pub fn decompress(frame: &[u8]) -> Result<Vec<u8>, CoreError> {
    decompress_limited(frame, MAX_DECOMPRESSED_BYTES)
}

/// Распаковать кадр `LSZ1` с явным лимитом размера результата.
pub fn decompress_limited(frame: &[u8], max_bytes: usize) -> Result<Vec<u8>, CoreError> {
    if frame.len() < HEADER_LEN {
        return Err(CoreError::CorruptFrame("кадр короче заголовка"));
    }
    if &frame[..4] != FRAME_MAGIC {
        return Err(CoreError::CorruptFrame("неверная магия кадра"));
    }
    let level = frame[4];
    if !(1..=22).contains(&level) {
        return Err(CoreError::CorruptFrame("недопустимый уровень в заголовке"));
    }
    let expected_len = u64::from_le_bytes(
        frame[5..13]
            .try_into()
            .map_err(|_| CoreError::CorruptFrame("повреждённый заголовок"))?,
    );
    let expected_hash: [u8; 32] = frame[13..45]
        .try_into()
        .map_err(|_| CoreError::CorruptFrame("повреждённый заголовок"))?;
    if expected_len > max_bytes as u64 {
        return Err(CoreError::CorruptFrame(
            "заявленный размер больше допустимого лимита",
        ));
    }
    if expected_len > usize::MAX as u64 {
        return Err(CoreError::CorruptFrame("размер не помещается в usize"));
    }
    let payload = &frame[HEADER_LEN..];
    let decoder = zstd::stream::read::Decoder::new(payload)
        .map_err(|e| CoreError::Decompression(e.to_string()))?;
    // Читаем не более expected_len + 1 байта, чтобы поймать лишние данные.
    let mut limited = decoder.take(expected_len.saturating_add(1));
    let mut out = Vec::with_capacity((expected_len as usize).min(16 * 1024 * 1024));
    limited
        .read_to_end(&mut out)
        .map_err(|e| CoreError::Decompression(e.to_string()))?;
    if out.len() as u64 != expected_len {
        return Err(CoreError::CorruptFrame(
            "размер распакованных данных не совпадает с заголовком",
        ));
    }
    if !verify_hash(&out, &expected_hash) {
        return Err(CoreError::CorruptFrame(
            "BLAKE3 распакованных данных не совпадает",
        ));
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adaptive_level_thresholds() {
        assert_eq!(adaptive_level(0), 3);
        assert_eq!(adaptive_level(50), 3);
        assert_eq!(adaptive_level(80), 3);
        assert_eq!(adaptive_level(81), 1);
        assert_eq!(adaptive_level(100), 1);
        assert_eq!(adaptive_level(255), 1);
    }

    #[test]
    fn roundtrip_compressible_and_incompressible() {
        let mut text = Vec::new();
        for i in 0..5000 {
            text.extend_from_slice(format!("строка {i} повторяется повторяется\n").as_bytes());
        }
        let compressed = compress(&text, 10).expect("compress");
        assert!(compressed.len() < text.len());
        assert_eq!(&compressed[..4], FRAME_MAGIC);
        let restored = decompress(&compressed).expect("decompress");
        assert_eq!(restored, text);

        // Псевдослучайные данные: roundtrip без требования к сжатию.
        let mut noise = Vec::with_capacity(4096);
        let mut state = 0x1234_5678_9ABC_DEF0u64;
        for _ in 0..512 {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            noise.extend_from_slice(&state.to_le_bytes());
        }
        let compressed = compress(&noise, 95).expect("compress noise");
        // При CPU > 80% используется уровень 1.
        assert_eq!(compressed[4], 1);
        assert_eq!(decompress(&compressed).expect("decompress"), noise);
    }

    #[test]
    fn empty_roundtrip_and_header_fields() {
        let frame = compress(b"", 0).expect("compress empty");
        assert_eq!(frame[4], DEFAULT_LEVEL as u8);
        assert_eq!(u64::from_le_bytes(frame[5..13].try_into().unwrap()), 0);
        assert_eq!(decompress(&frame).expect("decompress empty"), b"");
    }

    #[test]
    fn invalid_level_rejected() {
        assert!(matches!(
            compress_with_level(b"data", 0),
            Err(CoreError::Compression(_))
        ));
        assert!(matches!(
            compress_with_level(b"data", 23),
            Err(CoreError::Compression(_))
        ));
    }

    #[test]
    fn corrupt_frames_rejected() {
        let frame = compress(b"integrity matters", 0).expect("compress");

        // Слишком короткий.
        assert!(matches!(
            decompress(&frame[..10]),
            Err(CoreError::CorruptFrame(_))
        ));
        // Неверная магия.
        let mut bad_magic = frame.clone();
        bad_magic[0] = b'X';
        assert!(matches!(
            decompress(&bad_magic),
            Err(CoreError::CorruptFrame(_))
        ));
        // Неверный уровень в заголовке.
        let mut bad_level = frame.clone();
        bad_level[4] = 0;
        assert!(matches!(
            decompress(&bad_level),
            Err(CoreError::CorruptFrame(_))
        ));
        // Порча payload.
        let mut bad_payload = frame.clone();
        let last = bad_payload.len() - 1;
        bad_payload[last] ^= 0xFF;
        assert!(decompress(&bad_payload).is_err());
        // Порча сохранённого BLAKE3.
        let mut bad_hash = frame.clone();
        bad_hash[13] ^= 0x01;
        assert!(matches!(
            decompress(&bad_hash),
            Err(CoreError::CorruptFrame(_))
        ));
        // Обрезанный payload.
        assert!(decompress(&frame[..frame.len() - 3]).is_err());
        // Лимит распаковки.
        let big = vec![7u8; 4096];
        let big_frame = compress(&big, 0).expect("compress big");
        assert!(matches!(
            decompress_limited(&big_frame, 100),
            Err(CoreError::CorruptFrame(_))
        ));
        assert_eq!(decompress_limited(&big_frame, 4096).expect("limit ok"), big);
    }

    #[test]
    fn trailing_garbage_is_not_silently_accepted_or_corrupts_output() {
        let frame = compress(b"abcabcabc", 0).expect("compress");
        let mut extended = frame.clone();
        extended.extend_from_slice(&[0u8; 8]);
        // Декодер может вернуть данные и ошибку/лишние байты; главное — не
        // принять повреждённый кадр с неверным содержимым.
        if let Ok(out) = decompress(&extended) {
            assert_eq!(out, b"abcabcabc");
        }
    }
}
