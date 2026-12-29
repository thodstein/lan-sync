//! E2EE Telegram-мост LAN Sync v2.0 (этап 4): криптографические и
//! транспортно-независимые примитивы.
//!
//! Реализовано на чистом Rust:
//! * BIP-39 (генерация/валидация мнемоники, PBKDF2-HMAC-SHA512 seed);
//! * HKDF-SHA256 вывод доменных ключей `k_media/k_index/k_control/k_ai_vault`;
//! * ChaCha20-Poly1305 конверты с nonce/seq/UTC и случайным padding,
//!   кратно фиксированному блоку (скрытие размера/типа), шифрование имён и
//!   метаданных;
//! * anti-replay (порядковый номер, nonce, окно UTC ±300 с);
//! * token bucket + FLOOD_WAIT backoff, суточная квота 30 ГиБ;
//! * очередь `sync_queue_tg` (PENDING/UPLOADING/COMPLETED/FAILED) и 5 топиков.
//!
//! Сам MTProto-клиент (`grammers` + rustls) — сетевой адаптер следующего слоя;
//! он принимает готовые конверты из этого крейта.

#![forbid(unsafe_code)]

pub mod envelope;
pub mod keys;
pub mod mnemonic;
pub mod queue;
pub mod ratelimit;
pub mod replay;

pub use envelope::{
    decrypt_metadata, decrypt_name, encrypt_metadata, encrypt_name, open_envelope, parse_header,
    seal_envelope, ChunkCipher, EnvelopeHeader, EnvelopeKind, DECRYPT_OVERHEAD, DEFAULT_CHUNK_SIZE,
    DEFAULT_MAX_EXTRA_PAD_BLOCKS, DEFAULT_PAD_BLOCK, ENVELOPE_MAGIC, ENVELOPE_VERSION, HEADER_LEN,
    MAX_CHUNK_SIZE, MIN_CHUNK_SIZE, MIN_PROD_CHUNK_SIZE,
};
pub use keys::{
    derive_keyring, derive_keys_from_mnemonic, derive_subkey, KeyRing, KEY_DOMAIN_SALT, KEY_LEN,
};
pub use mnemonic::{
    entropy_for_words, generate_mnemonic, mnemonic_from_entropy, mnemonic_to_seed,
    validate_mnemonic, BIP39_SEED_LEN,
};
pub use queue::{QueueItem, QueueStatus, SyncQueue, Topic};
pub use ratelimit::{
    DailyQuota, FloodWaitBackoff, QuotaError, TokenBucket, DEFAULT_DAILY_QUOTA_BYTES,
};
pub use replay::{ReplayError, ReplayGuard, MAX_CLOCK_SKEW_SECS};

/// Ошибки Telegram-крипто/очереди.
#[derive(Debug, Clone, thiserror::Error, PartialEq)]
pub enum TgError {
    #[error("ошибка BIP-39: {0}")]
    Bip39(String),
    #[error("некорректный конверт: {0}")]
    InvalidEnvelope(&'static str),
    #[error("неподдерживаемая версия конверта: {0}")]
    UnsupportedVersion(u8),
    #[error("неизвестный тип конверта: {0}")]
    UnsupportedKind(u8),
    #[error("ошибка аутентификации/расшифровки конверта")]
    DecryptFailed,
    #[error("некорректный размер чанка: {0}")]
    InvalidChunkSize(usize),
    #[error("открытый текст больше допустимого: {0} > {1}")]
    PlaintextTooLarge(usize, usize),
    #[error("некорректный размер padding-блока: {0}")]
    InvalidPadBlock(usize),
    #[error("некорректный ключ: {0}")]
    InvalidKey(&'static str),
    #[error("некорректная конфигурация квоты: {0}")]
    InvalidQuota(String),
    #[error("очередь: {0}")]
    Queue(String),
    #[error("неизвестный топик: {0}")]
    InvalidTopic(String),
    #[error("ошибка сериализации: {0}")]
    Serialization(String),
}
