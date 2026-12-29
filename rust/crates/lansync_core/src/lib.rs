//! Ядро LAN Sync v2.0: хеширование BLAKE3, content-defined chunking (FastCDC)
//! и адаптивное zstd-сжатие с проверкой целостности.
//!
//! Крейт не использует `unsafe`, платформенных API и внешних исполняемых сред:
//! только чистый Rust и минимальные библиотеки (`blake3`, `zstd`, `thiserror`).

#![forbid(unsafe_code)]

pub mod cdc;
pub mod compression;
pub mod hash;

pub use cdc::{
    chunk_digests, chunk_slices, verify_chunk_digests, ChunkDigest, FastCdc, StreamChunker,
    AVG_CHUNK_SIZE, MAX_CHUNK_SIZE, MIN_CHUNK_SIZE,
};
pub use compression::{
    adaptive_level, compress, compress_with_level, decompress, decompress_limited, DEFAULT_LEVEL,
    FRAME_MAGIC, HEADER_LEN, HIGH_CPU_LEVEL, HIGH_CPU_THRESHOLD, MAX_DECOMPRESSED_BYTES,
};
pub use hash::{
    blake3_hash, blake3_hash_file, blake3_hash_reader, blake3_hex, constant_time_eq,
    parse_hash_hex, verify_hash, HASH_LEN,
};

/// Ошибки ядра.
#[derive(Debug, thiserror::Error)]
pub enum CoreError {
    #[error("ошибка ввода-вывода: {0}")]
    Io(#[from] std::io::Error),
    #[error("некорректные параметры FastCDC: {0}")]
    InvalidChunkParams(String),
    #[error("некорректный BLAKE3-хеш: {0}")]
    InvalidHash(String),
    #[error("ошибка сжатия: {0}")]
    Compression(String),
    #[error("ошибка распаковки: {0}")]
    Decompression(String),
    #[error("повреждённый кадр: {0}")]
    CorruptFrame(&'static str),
    #[error("несовпадение BLAKE3 чанка #{0}")]
    ChunkMismatch(usize),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn known_blake3_vectors_re_exported() {
        // Официальные тестовые векторы BLAKE3 для пустого ввода и "abc".
        assert_eq!(
            blake3_hex(b""),
            "af1349b9f5f9a1a6a0404dea36dcc9499bcb25c9adc112b7cc9a93cae41f3262"
        );
        assert_eq!(
            blake3_hex(b"abc"),
            "6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85"
        );
    }
}
