//! Сетевой слой LAN Sync v2.0 (чистая проверяемая логика).
//!
//! Крейт реализует детерминированные части сетевого конвейера без реальных
//! сокетов: планирование приёма `.sync-tmp` → BLAKE3 → атомарный rename в
//! `/YYYY/MM/DD/<hash>.<ext>`, `.conflict-copy`, resume-план чанков, TLS
//! SHA-256 pinning, WoL Magic Packet и token bucket лимитер.
//!
//! Реальные адаптеры (QUIC/`quinn`, `axum`, mDNS, `iroh`) подключаются
//! следующим слоем и используют эти функции как эталонную логику.

#![forbid(unsafe_code)]

pub mod ingest;
pub mod ratelimit;
pub mod resume;
pub mod tls_pin;
pub mod wol;

pub use ingest::{
    conflict_copy_path, normalize_extension, plan_ingest, safe_join, validate_content_hash,
    validate_extension, verify_ingested_bytes, DateParts, DestinationState, IngestOutcome,
    IngestPlan, CONFLICT_MARKER, SYNC_TMP_DIR,
};
pub use ratelimit::TokenBucket;
pub use resume::{plan_resume, ResumePlan, MAX_RESUME_CHUNK_SIZE};
pub use tls_pin::{constant_time_eq, verify_pinned_certificate, TlsFingerprint, FINGERPRINT_LEN};
pub use wol::{
    magic_packet, magic_packet_from_str, parse_mac, validate_wol_target, MAC_LEN, MAGIC_PACKET_LEN,
};

/// Ошибки сетевого слоя.
#[derive(Debug, Clone, thiserror::Error, PartialEq, Eq)]
pub enum NetError {
    #[error("недопустимое расширение файла: {0}")]
    InvalidExtension(String),
    #[error("небезопасный путь: {0}")]
    InvalidPath(String),
    #[error("некорректный BLAKE3-хеш: {0}")]
    InvalidHash(String),
    #[error("некорректная дата: {0}")]
    InvalidDate(String),
    #[error("некорректное имя временного файла: {0}")]
    InvalidTmpName(String),
    #[error("номер conflict-copy должен быть >= 1")]
    InvalidConflictAttempt,
    #[error("некорректный размер чанка: {0}")]
    InvalidChunkSize(u64),
    #[error("offset {offset} больше размера файла {total}")]
    OffsetOutOfRange { offset: u64, total: u64 },
    #[error("некорректный SHA-256 отпечаток: {0}")]
    InvalidFingerprint(String),
    #[error("некорректный MAC-адрес: {0}")]
    InvalidMac(String),
    #[error("MAC-адрес не может быть широковещательным/мультикаст/нулевым")]
    InvalidWolTarget,
    #[error("некорректная конфигурация лимитера: {0}")]
    InvalidRateConfig(String),
    #[error("BLAKE3 не совпадает: ожидалось {expected}, получено {actual}")]
    HashMismatch { expected: String, actual: String },
}
