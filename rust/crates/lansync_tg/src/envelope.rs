//! ChaCha20-Poly1305 конверты для чанков, имён и метаданных.
//!
//! Формат конверта `LSTG`:
//! ```text
//! magic[4]="LSTG" | version u8 | kind u8 | flags u16 | seq_no u64 |
//! timestamp_secs i64 | plaintext_len u32 | pad_block u32 | nonce[12] | ciphertext
//! ```
//! Заголовок целиком (включая nonce) передаётся как AAD, поэтому подмена
//! `seq_no`, типа, времени или nonce приводит к ошибке аутентификации.
//! Открытый текст дополняется случайными байтами до длины, кратной
//! `pad_block`, плюс случайное число (0..=2) дополнительных блоков — это
//! скрывает точный размер и тип содержимого.

use chacha20poly1305::aead::{Aead, KeyInit, Payload};
use chacha20poly1305::{ChaCha20Poly1305, Key, Nonce};
use rand::rngs::OsRng;
use rand::{Rng, RngCore};

use crate::TgError;

/// Магия конверта.
pub const ENVELOPE_MAGIC: &[u8; 4] = b"LSTG";
/// Версия формата.
pub const ENVELOPE_VERSION: u8 = 1;
/// Размер nonce ChaCha20-Poly1305.
pub const NONCE_LEN: usize = 12;
/// Размер тега Poly1305.
pub const TAG_LEN: usize = 16;
/// Длина заголовка конверта.
pub const HEADER_LEN: usize = 44;
/// Минимальный размер ciphertext (пустой plaintext + тег).
pub const DECRYPT_OVERHEAD: usize = HEADER_LEN + TAG_LEN;

/// Размер чанка по умолчанию: 24 МиБ (в пределах 16–32 МиБ).
pub const DEFAULT_CHUNK_SIZE: usize = 24 * 1024 * 1024;
/// Минимальный допустимый chunk_size (для тестов/малых конфигураций).
pub const MIN_CHUNK_SIZE: usize = 1024;
/// Максимальный размер чанка: 32 МиБ.
pub const MAX_CHUNK_SIZE: usize = 32 * 1024 * 1024;
/// Нижняя граница продакшн-чанка: 16 МиБ.
pub const MIN_PROD_CHUNK_SIZE: usize = 16 * 1024 * 1024;
/// Фиксированный блок padding по умолчанию (4 КиБ).
pub const DEFAULT_PAD_BLOCK: usize = 4096;
/// Максимум дополнительных случайных блоков padding.
pub const DEFAULT_MAX_EXTRA_PAD_BLOCKS: usize = 2;

/// Тип зашифрованного конверта (влияет только на выбор доменного ключа
/// вызывающим кодом и на семантику, но входит в AAD).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum EnvelopeKind {
    MediaChunk = 1,
    IndexChunk = 2,
    Control = 3,
    AiVault = 4,
    Name = 5,
    Metadata = 6,
}

impl EnvelopeKind {
    pub fn from_u8(value: u8) -> Result<Self, TgError> {
        match value {
            1 => Ok(Self::MediaChunk),
            2 => Ok(Self::IndexChunk),
            3 => Ok(Self::Control),
            4 => Ok(Self::AiVault),
            5 => Ok(Self::Name),
            6 => Ok(Self::Metadata),
            other => Err(TgError::UnsupportedKind(other)),
        }
    }

    pub fn as_u8(self) -> u8 {
        self as u8
    }
}

/// Разобранный заголовок конверта.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct EnvelopeHeader {
    pub version: u8,
    pub kind: EnvelopeKind,
    pub flags: u16,
    pub seq_no: u64,
    pub timestamp_secs: i64,
    pub plaintext_len: u32,
    pub pad_block: u32,
    pub nonce: [u8; NONCE_LEN],
}

impl EnvelopeHeader {
    fn encode(&self) -> [u8; HEADER_LEN] {
        let mut out = [0u8; HEADER_LEN];
        out[0..4].copy_from_slice(ENVELOPE_MAGIC);
        out[4] = self.version;
        out[5] = self.kind.as_u8();
        out[6..8].copy_from_slice(&self.flags.to_le_bytes());
        out[8..16].copy_from_slice(&self.seq_no.to_le_bytes());
        out[16..24].copy_from_slice(&self.timestamp_secs.to_le_bytes());
        out[24..28].copy_from_slice(&self.plaintext_len.to_le_bytes());
        out[28..32].copy_from_slice(&self.pad_block.to_le_bytes());
        out[32..44].copy_from_slice(&self.nonce);
        out
    }
}

/// Зашифровать `plaintext` в конверт `LSTG`.
///
/// `pad_block > 0`; `max_extra_blocks` — максимум случайных дополнительных
/// блоков (0..=16).
pub fn seal_envelope(
    key: &[u8; 32],
    kind: EnvelopeKind,
    seq_no: u64,
    timestamp_secs: i64,
    plaintext: &[u8],
    pad_block: usize,
    max_extra_blocks: usize,
) -> Result<Vec<u8>, TgError> {
    seal_envelope_with_rng(
        key,
        kind,
        seq_no,
        timestamp_secs,
        plaintext,
        pad_block,
        max_extra_blocks,
        &mut OsRng,
    )
}

#[allow(clippy::too_many_arguments)]
fn seal_envelope_with_rng<R: RngCore>(
    key: &[u8; 32],
    kind: EnvelopeKind,
    seq_no: u64,
    timestamp_secs: i64,
    plaintext: &[u8],
    pad_block: usize,
    max_extra_blocks: usize,
    rng: &mut R,
) -> Result<Vec<u8>, TgError> {
    if pad_block == 0 || pad_block > 1024 * 1024 {
        return Err(TgError::InvalidPadBlock(pad_block));
    }
    if max_extra_blocks > 16 {
        return Err(TgError::InvalidPadBlock(max_extra_blocks));
    }
    let plaintext_len = u32::try_from(plaintext.len())
        .map_err(|_| TgError::PlaintextTooLarge(plaintext.len(), u32::MAX as usize))?;
    let base = plaintext.len().div_ceil(pad_block) * pad_block;
    let max_padded = base
        .checked_add(max_extra_blocks * pad_block)
        .ok_or(TgError::InvalidPadBlock(pad_block))?;
    if max_padded > MAX_CHUNK_SIZE + 16 * 1024 * 1024 {
        return Err(TgError::PlaintextTooLarge(plaintext.len(), MAX_CHUNK_SIZE));
    }
    // Случайное число дополнительных блоков 0..=max_extra_blocks.
    let extra_blocks = if max_extra_blocks == 0 {
        0
    } else {
        rng.gen_range(0..=max_extra_blocks)
    };
    let padded_len = base + extra_blocks * pad_block;
    let mut padded = Vec::with_capacity(padded_len);
    padded.extend_from_slice(plaintext);
    let padding_len = padded_len - plaintext.len();
    if padding_len > 0 {
        let start = padded.len();
        padded.resize(padded_len, 0u8);
        rng.fill_bytes(&mut padded[start..]);
    }

    let mut nonce_bytes = [0u8; NONCE_LEN];
    rng.fill_bytes(&mut nonce_bytes);
    let header = EnvelopeHeader {
        version: ENVELOPE_VERSION,
        kind,
        flags: 0,
        seq_no,
        timestamp_secs,
        plaintext_len,
        pad_block: pad_block as u32,
        nonce: nonce_bytes,
    };
    let aad = header.encode();
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let ciphertext = cipher
        .encrypt(
            Nonce::from_slice(&nonce_bytes),
            Payload {
                msg: &padded,
                aad: &aad,
            },
        )
        .map_err(|_| TgError::DecryptFailed)?;
    // Затираем промежуточный буфер с открытым текстом.
    padded.fill(0);
    let mut out = Vec::with_capacity(HEADER_LEN + ciphertext.len());
    out.extend_from_slice(&aad);
    out.extend_from_slice(&ciphertext);
    Ok(out)
}

/// Разобрать заголовок без расшифровки (для anti-replay/маршрутизации).
pub fn parse_header(bytes: &[u8]) -> Result<EnvelopeHeader, TgError> {
    if bytes.len() < HEADER_LEN {
        return Err(TgError::InvalidEnvelope("конверт короче заголовка"));
    }
    if &bytes[0..4] != ENVELOPE_MAGIC {
        return Err(TgError::InvalidEnvelope("неверная магия"));
    }
    let version = bytes[4];
    if version != ENVELOPE_VERSION {
        return Err(TgError::UnsupportedVersion(version));
    }
    let kind = EnvelopeKind::from_u8(bytes[5])?;
    let flags = u16::from_le_bytes([bytes[6], bytes[7]]);
    let seq_no = u64::from_le_bytes(bytes[8..16].try_into().expect("8 байт seq"));
    let timestamp_secs = i64::from_le_bytes(bytes[16..24].try_into().expect("8 байт времени"));
    let plaintext_len = u32::from_le_bytes(bytes[24..28].try_into().expect("4 байта длины"));
    let pad_block = u32::from_le_bytes(bytes[28..32].try_into().expect("4 байта блока"));
    let mut nonce = [0u8; NONCE_LEN];
    nonce.copy_from_slice(&bytes[32..44]);
    if pad_block == 0 || pad_block > 1024 * 1024 {
        return Err(TgError::InvalidEnvelope("некорректный pad_block"));
    }
    Ok(EnvelopeHeader {
        version,
        kind,
        flags,
        seq_no,
        timestamp_secs,
        plaintext_len,
        pad_block,
        nonce,
    })
}

/// Расшифровать и проверить конверт.
pub fn open_envelope(key: &[u8; 32], bytes: &[u8]) -> Result<(EnvelopeHeader, Vec<u8>), TgError> {
    let header = parse_header(bytes)?;
    if bytes.len() < HEADER_LEN + TAG_LEN {
        return Err(TgError::InvalidEnvelope("нет ciphertext/тега"));
    }
    let aad = &bytes[..HEADER_LEN];
    let ciphertext = &bytes[HEADER_LEN..];
    let cipher = ChaCha20Poly1305::new(Key::from_slice(key));
    let decrypted = cipher
        .decrypt(
            Nonce::from_slice(&header.nonce),
            Payload {
                msg: ciphertext,
                aad,
            },
        )
        .map_err(|_| TgError::DecryptFailed)?;
    let padded_len = decrypted.len();
    let pad_block = header.pad_block as usize;
    if padded_len % pad_block != 0 {
        return Err(TgError::InvalidEnvelope(
            "длина открытого текста не кратна pad_block",
        ));
    }
    let plaintext_len = header.plaintext_len as usize;
    if plaintext_len > padded_len {
        return Err(TgError::InvalidEnvelope(
            "plaintext_len больше расшифрованного буфера",
        ));
    }
    Ok((header, decrypted[..plaintext_len].to_vec()))
}

/// Шифратор чанков с настройками padding и ограничением размера.
#[derive(Clone)]
pub struct ChunkCipher {
    key: [u8; 32],
    chunk_size: usize,
    pad_block: usize,
    max_extra_pad_blocks: usize,
}

impl std::fmt::Debug for ChunkCipher {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ChunkCipher")
            .field("chunk_size", &self.chunk_size)
            .field("pad_block", &self.pad_block)
            .field("max_extra_pad_blocks", &self.max_extra_pad_blocks)
            .finish_non_exhaustive()
    }
}

impl ChunkCipher {
    /// Создать шифратор; `chunk_size` в диапазоне 1024..=32 МиБ.
    /// Продакшн-диапазон 16–32 МиБ (`DEFAULT_CHUNK_SIZE` = 24 МиБ).
    pub fn new(key: [u8; 32], chunk_size: usize) -> Result<Self, TgError> {
        if !(MIN_CHUNK_SIZE..=MAX_CHUNK_SIZE).contains(&chunk_size) {
            return Err(TgError::InvalidChunkSize(chunk_size));
        }
        Ok(Self {
            key,
            chunk_size,
            pad_block: DEFAULT_PAD_BLOCK,
            max_extra_pad_blocks: DEFAULT_MAX_EXTRA_PAD_BLOCKS,
        })
    }

    /// Продакшн-конструктор: chunk_size обязан быть в 16–32 МиБ.
    pub fn new_production(key: [u8; 32], chunk_size: usize) -> Result<Self, TgError> {
        if !(MIN_PROD_CHUNK_SIZE..=MAX_CHUNK_SIZE).contains(&chunk_size) {
            return Err(TgError::InvalidChunkSize(chunk_size));
        }
        let mut cipher = Self::new(key, chunk_size)?;
        cipher.max_extra_pad_blocks = DEFAULT_MAX_EXTRA_PAD_BLOCKS;
        Ok(cipher)
    }

    /// Настроить padding (для тестов/малых блоков).
    pub fn with_padding(
        mut self,
        pad_block: usize,
        max_extra_pad_blocks: usize,
    ) -> Result<Self, TgError> {
        if pad_block == 0 || pad_block > 1024 * 1024 || max_extra_pad_blocks > 16 {
            return Err(TgError::InvalidPadBlock(pad_block));
        }
        self.pad_block = pad_block;
        self.max_extra_pad_blocks = max_extra_pad_blocks;
        Ok(self)
    }

    pub fn chunk_size(&self) -> usize {
        self.chunk_size
    }

    pub fn pad_block(&self) -> usize {
        self.pad_block
    }

    /// Зашифровать чанк (длина открытого текста ≤ chunk_size).
    pub fn seal_chunk(
        &self,
        seq_no: u64,
        timestamp_secs: i64,
        plaintext: &[u8],
    ) -> Result<Vec<u8>, TgError> {
        if plaintext.len() > self.chunk_size {
            return Err(TgError::PlaintextTooLarge(plaintext.len(), self.chunk_size));
        }
        seal_envelope(
            &self.key,
            EnvelopeKind::MediaChunk,
            seq_no,
            timestamp_secs,
            plaintext,
            self.pad_block,
            self.max_extra_pad_blocks,
        )
    }

    /// Расшифровать чанк.
    pub fn open_chunk(&self, bytes: &[u8]) -> Result<(EnvelopeHeader, Vec<u8>), TgError> {
        open_envelope(&self.key, bytes)
    }
}

/// Зашифровать имя файла (тип `Name`) — ключ домена `k_index`/`k_media` на
/// усмотрение вызывающего (по умолчанию используется `k_index`).
pub fn encrypt_name(
    key: &[u8; 32],
    seq_no: u64,
    timestamp_secs: i64,
    name: &str,
) -> Result<Vec<u8>, TgError> {
    seal_envelope(
        key,
        EnvelopeKind::Name,
        seq_no,
        timestamp_secs,
        name.as_bytes(),
        DEFAULT_PAD_BLOCK,
        DEFAULT_MAX_EXTRA_PAD_BLOCKS,
    )
}

/// Расшифровать имя файла.
pub fn decrypt_name(key: &[u8; 32], envelope: &[u8]) -> Result<String, TgError> {
    let (header, bytes) = open_envelope(key, envelope)?;
    if header.kind != EnvelopeKind::Name {
        return Err(TgError::InvalidEnvelope("ожидался конверт имени"));
    }
    String::from_utf8(bytes).map_err(|_| TgError::InvalidEnvelope("имя не UTF-8"))
}

/// Зашифровать метаданные (JSON/произвольные байты) с типом `Metadata`.
pub fn encrypt_metadata(
    key: &[u8; 32],
    seq_no: u64,
    timestamp_secs: i64,
    metadata: &[u8],
) -> Result<Vec<u8>, TgError> {
    seal_envelope(
        key,
        EnvelopeKind::Metadata,
        seq_no,
        timestamp_secs,
        metadata,
        DEFAULT_PAD_BLOCK,
        DEFAULT_MAX_EXTRA_PAD_BLOCKS,
    )
}

/// Расшифровать метаданные.
pub fn decrypt_metadata(key: &[u8; 32], envelope: &[u8]) -> Result<Vec<u8>, TgError> {
    let (header, bytes) = open_envelope(key, envelope)?;
    if header.kind != EnvelopeKind::Metadata {
        return Err(TgError::InvalidEnvelope("ожидался конверт метаданных"));
    }
    Ok(bytes)
}

#[cfg(test)]
mod tests {
    use super::*;
    use rand::rngs::StdRng;
    use rand::SeedableRng;

    fn key(byte: u8) -> [u8; 32] {
        [byte; 32]
    }

    #[test]
    fn seal_open_roundtrip_with_bound_header() {
        let k = key(0x11);
        let plaintext = b"secret media chunk payload";
        let env = seal_envelope(
            &k,
            EnvelopeKind::MediaChunk,
            42,
            1_800_000_000,
            plaintext,
            64,
            2,
        )
        .unwrap();
        assert_eq!(&env[..4], ENVELOPE_MAGIC);
        let header = parse_header(&env).unwrap();
        assert_eq!(header.version, ENVELOPE_VERSION);
        assert_eq!(header.kind, EnvelopeKind::MediaChunk);
        assert_eq!(header.seq_no, 42);
        assert_eq!(header.timestamp_secs, 1_800_000_000);
        assert_eq!(header.plaintext_len, plaintext.len() as u32);
        assert_eq!(header.pad_block, 64);

        let (h2, opened) = open_envelope(&k, &env).unwrap();
        assert_eq!(h2, header);
        assert_eq!(opened, plaintext);

        // Padding: длина ciphertext (без тега) кратна pad_block.
        assert_eq!((env.len() - HEADER_LEN - TAG_LEN) % 64, 0);
        // И в заголовке, и в конверте нет открытого текста.
        assert!(!env.windows(plaintext.len()).any(|w| w == plaintext));
    }

    #[test]
    fn empty_and_block_aligned_plaintext() {
        let k = key(0x22);
        let env = seal_envelope(&k, EnvelopeKind::Control, 1, 100, b"", 32, 1).unwrap();
        let (_, opened) = open_envelope(&k, &env).unwrap();
        assert!(opened.is_empty());
        assert_eq!((env.len() - HEADER_LEN - TAG_LEN) % 32, 0);

        let exact = vec![0xABu8; 64];
        let env = seal_envelope(&k, EnvelopeKind::Control, 2, 100, &exact, 32, 0).unwrap();
        let (h, opened) = open_envelope(&k, &env).unwrap();
        assert_eq!(h.plaintext_len, 64);
        assert_eq!(opened, exact);
        // max_extra_blocks=0 → ровно ceil(64/32)*32 = 64 байт открытого текста.
        assert_eq!(env.len(), HEADER_LEN + 64 + TAG_LEN);
    }

    #[test]
    fn random_padding_hides_exact_size_and_is_random() {
        let k = key(0x33);
        let mut rng = StdRng::seed_from_u64(7);
        let plaintext = b"same length message";
        let mut lengths = std::collections::BTreeSet::new();
        for seq in 0..24u64 {
            let env = seal_envelope_with_rng(
                &k,
                EnvelopeKind::MediaChunk,
                seq,
                1000,
                plaintext,
                256,
                2,
                &mut rng,
            )
            .unwrap();
            let ct_padded = env.len() - HEADER_LEN - TAG_LEN;
            assert_eq!(ct_padded % 256, 0);
            lengths.insert(ct_padded);
            let (_, opened) = open_envelope(&k, &env).unwrap();
            assert_eq!(opened, plaintext);
        }
        // base=256, extra 0..2 → возможны 256/512/768; должны встретиться разные.
        assert!(
            lengths.len() >= 2,
            "padding должен варьироваться: {lengths:?}"
        );
        for l in &lengths {
            assert!([256usize, 512, 768].contains(l));
        }

        // Два конверта одного plaintext различаются nonce и ciphertext.
        let a = seal_envelope(&k, EnvelopeKind::MediaChunk, 1, 1000, plaintext, 256, 0).unwrap();
        let b = seal_envelope(&k, EnvelopeKind::MediaChunk, 1, 1000, plaintext, 256, 0).unwrap();
        assert_ne!(a, b);
        assert_ne!(a[HEADER_LEN..], b[HEADER_LEN..]);
    }

    #[test]
    fn tampering_and_wrong_key_are_rejected() {
        let k = key(0x44);
        let env = seal_envelope(&k, EnvelopeKind::MediaChunk, 5, 2000, b"payload", 64, 0).unwrap();
        assert!(open_envelope(&k, &env).is_ok());

        // Неверный ключ.
        assert_eq!(open_envelope(&key(0x45), &env), Err(TgError::DecryptFailed));
        // Порча ciphertext.
        let mut bad = env.clone();
        let last = bad.len() - 1;
        bad[last] ^= 0x01;
        assert_eq!(open_envelope(&k, &bad), Err(TgError::DecryptFailed));
        // Подмена seq_no в заголовке → AAD не совпадает.
        let mut bad = env.clone();
        bad[8] ^= 0x01;
        assert_eq!(open_envelope(&k, &bad), Err(TgError::DecryptFailed));
        // Подмена kind.
        let mut bad = env.clone();
        bad[5] = EnvelopeKind::Control.as_u8();
        assert_eq!(open_envelope(&k, &bad), Err(TgError::DecryptFailed));
        // Подмена timestamp.
        let mut bad = env.clone();
        bad[16] ^= 0x01;
        assert_eq!(open_envelope(&k, &bad), Err(TgError::DecryptFailed));
        // Подмена nonce.
        let mut bad = env.clone();
        bad[32] ^= 0x01;
        assert_eq!(open_envelope(&k, &bad), Err(TgError::DecryptFailed));
        // Неверная магия/версия/тип/усечение.
        let mut bad = env.clone();
        bad[0] = b'X';
        assert!(matches!(
            open_envelope(&k, &bad),
            Err(TgError::InvalidEnvelope(_))
        ));
        let mut bad = env.clone();
        bad[4] = 2;
        assert_eq!(open_envelope(&k, &bad), Err(TgError::UnsupportedVersion(2)));
        let mut bad = env.clone();
        bad[5] = 99;
        assert_eq!(open_envelope(&k, &bad), Err(TgError::UnsupportedKind(99)));
        assert!(open_envelope(&k, &env[..HEADER_LEN - 1]).is_err());
        assert!(open_envelope(&k, &env[..HEADER_LEN + 5]).is_err());
    }

    #[test]
    fn chunk_cipher_roundtrip_and_limits() {
        let k = key(0x55);
        let cipher = ChunkCipher::new(k, 4096)
            .unwrap()
            .with_padding(256, 1)
            .unwrap();
        assert_eq!(cipher.chunk_size(), 4096);
        assert_eq!(cipher.pad_block(), 256);
        let chunk: Vec<u8> = (0..4096u32).map(|i| (i % 251) as u8).collect();
        let sealed = cipher.seal_chunk(10, 12345, &chunk).unwrap();
        let (header, opened) = cipher.open_chunk(&sealed).unwrap();
        assert_eq!(header.kind, EnvelopeKind::MediaChunk);
        assert_eq!(header.seq_no, 10);
        assert_eq!(opened, chunk);
        // Открытый текст больше chunk_size отклоняется.
        assert!(matches!(
            cipher.seal_chunk(11, 12345, &vec![0u8; 4097]),
            Err(TgError::PlaintextTooLarge(4097, 4096))
        ));
        // Неверный размер чанка.
        assert!(ChunkCipher::new(k, MIN_CHUNK_SIZE - 1).is_err());
        assert!(ChunkCipher::new(k, MAX_CHUNK_SIZE + 1).is_err());
        assert!(ChunkCipher::new_production(k, MIN_PROD_CHUNK_SIZE - 1).is_err());
        assert!(ChunkCipher::new_production(k, DEFAULT_CHUNK_SIZE).is_ok());
        assert!(ChunkCipher::new_production(k, MIN_PROD_CHUNK_SIZE).is_ok());
        assert!(ChunkCipher::new_production(k, MAX_CHUNK_SIZE).is_ok());
        assert_eq!(DEFAULT_CHUNK_SIZE, 24 * 1024 * 1024);
        assert_eq!(1_048_576 * 16, MIN_PROD_CHUNK_SIZE);
        assert_eq!(1_048_576 * 32, MAX_CHUNK_SIZE);
    }

    #[test]
    fn names_and_metadata_encryption() {
        let k = key(0x66);
        let secret_name = "Отпуск 2026 — паспорт.jpg";
        let env = encrypt_name(&k, 1, 100, secret_name).unwrap();
        assert!(!env
            .windows(secret_name.len())
            .any(|w| w == secret_name.as_bytes()));
        assert_eq!(decrypt_name(&k, &env).unwrap(), secret_name);
        // Нельзя расшифровать имя как метаданные и наоборот.
        assert!(decrypt_metadata(&k, &env).is_err());

        let meta = br#"{"size":123,"mime":"image/jpeg","gps":[55.7,37.6]}"#;
        let env = encrypt_metadata(&k, 2, 100, meta).unwrap();
        assert!(!env.windows(8).any(|w| w == b"image/jp"));
        assert_eq!(decrypt_metadata(&k, &env).unwrap(), meta);
        assert!(decrypt_name(&k, &env).is_err());
        assert!(decrypt_name(&key(0x67), &encrypt_name(&k, 3, 100, "x").unwrap()).is_err());
    }

    #[test]
    fn seal_validation_errors() {
        let k = key(0x77);
        assert!(matches!(
            seal_envelope(&k, EnvelopeKind::MediaChunk, 1, 1, b"x", 0, 1),
            Err(TgError::InvalidPadBlock(0))
        ));
        assert!(matches!(
            seal_envelope(&k, EnvelopeKind::MediaChunk, 1, 1, b"x", 16, 17),
            Err(TgError::InvalidPadBlock(17))
        ));
    }
}
