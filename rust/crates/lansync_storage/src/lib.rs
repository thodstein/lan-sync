//! Хранилище LAN Sync v2.0: квантование эмбеддингов, косинусный поиск,
//! оценка объёма кэша и версионированный формат записи вектора.
//!
//! ## Согласование размеров векторов
//!
//! * Полный `int8` (1 байт/измерение): 512 байт для 512-dim и 768 байт для
//!   768-dim, плюс `f32` scale на вектор.
//! * Компактный `Packed2` (2 бита/измерение): 128 байт для 512-dim и 192 байта
//!   для 768-dim — именно этот формат даёт бюджет «~75 МБ на 30 000 ассетов»
//!   из плана v2.0. Коды 2 бит индексируют int8-палитру уровней
//!   `[-3, -1, 1, 3]`, умноженную на `f32` scale вектора.
//!
//! Оба формата поддерживаются версионированной записью `LSV1` (заголовок +
//! BLAKE3-контрольная сумма).

#![forbid(unsafe_code)]

pub mod index;
pub mod record;
pub mod vector;

pub use index::{search_packed, search_top_k, IndexedVector, SearchHit, VectorIndex};
pub use record::{VectorEncoding, VectorRecord, RECORD_MAGIC, RECORD_VERSION};
pub use vector::{
    cosine_similarity, dequantize_int8, l2_norm, l2_normalize, quantize_int8, Packed2Vector,
    QuantizedInt8, CLIP_DIM_512, CLIP_DIM_768, INT8_BYTES_512, INT8_BYTES_768, PACKED2_BYTES_512,
    PACKED2_BYTES_768,
};

/// Ошибки хранилища векторов.
#[derive(Debug, Clone, thiserror::Error, PartialEq)]
pub enum StorageError {
    #[error("пустой вектор")]
    EmptyVector,
    #[error("недопустимая размерность вектора: {0}")]
    InvalidDim(usize),
    #[error("несовпадение размерности векторов: {0} и {1}")]
    DimMismatch(usize, usize),
    #[error("нечисловое значение (NaN/Inf)")]
    NonFinite,
    #[error("нулевая норма вектора")]
    ZeroNorm,
    #[error("дублирующийся id {0}")]
    DuplicateId(u64),
    #[error("неподдерживаемая версия записи: {0}")]
    UnsupportedVersion(u16),
    #[error("повреждённая запись: {0}")]
    CorruptRecord(String),
    #[error("несовпадение контрольной суммы записи")]
    ChecksumMismatch,
}

/// Базовая оценка кэша для 30 000 ассетов (значения из плана v2.0).
pub const BASELINE_ASSETS: usize = 30_000;
/// Метаданные/таймлайн: ~45 МБ на 30 000 ассетов = 1500 байт/ассет.
pub const METADATA_BYTES_PER_ASSET: u64 = 1_500;
/// Лица/векторы/индексы: ~75 МБ на 30 000 ассетов = 2500 байт/ассет.
pub const VECTOR_BYTES_PER_ASSET: u64 = 2_500;
/// Превью WebP/AVIF 360px q75/q60: ~540 МБ на 30 000 ассетов = 18 000 байт/ассет.
pub const PREVIEW_BYTES_PER_ASSET: u64 = 18_000;

/// Разбивка оценки объёма кэша (в байтах, десятичные единицы).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CacheEstimate {
    pub assets: usize,
    pub metadata_bytes: u64,
    pub vectors_bytes: u64,
    pub previews_bytes: u64,
    pub total_bytes: u64,
}

impl CacheEstimate {
    /// Общий объём в МиБ (1 МиБ = 1 048 576 байт).
    pub fn total_mib(&self) -> f64 {
        self.total_bytes as f64 / (1024.0 * 1024.0)
    }
}

/// Оценка объёма кэша для `asset_count` ассетов.
///
/// Для 30 000 ассетов: 45 МБ метаданных + 75 МБ векторов + 540 МБ превью =
/// 660 000 000 байт (~629.4 МиБ, «~660 МБ» в плане).
pub fn estimate_cache_bytes(asset_count: usize) -> CacheEstimate {
    let n = asset_count as u64;
    let metadata_bytes = n * METADATA_BYTES_PER_ASSET;
    let vectors_bytes = n * VECTOR_BYTES_PER_ASSET;
    let previews_bytes = n * PREVIEW_BYTES_PER_ASSET;
    CacheEstimate {
        assets: asset_count,
        metadata_bytes,
        vectors_bytes,
        previews_bytes,
        total_bytes: metadata_bytes + vectors_bytes + previews_bytes,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cache_estimate_for_30k_assets_matches_plan() {
        let est = estimate_cache_bytes(BASELINE_ASSETS);
        assert_eq!(est.metadata_bytes, 45_000_000);
        assert_eq!(est.vectors_bytes, 75_000_000);
        assert_eq!(est.previews_bytes, 540_000_000);
        assert_eq!(est.total_bytes, 660_000_000);
        assert!((est.total_mib() - 629.425).abs() < 0.01);
        assert_eq!(est.assets, 30_000);
    }

    #[test]
    fn cache_estimate_zero_and_linear() {
        let zero = estimate_cache_bytes(0);
        assert_eq!(zero.total_bytes, 0);
        assert_eq!(zero.metadata_bytes, 0);
        let dbl = estimate_cache_bytes(60_000);
        assert_eq!(
            dbl.total_bytes,
            2 * estimate_cache_bytes(30_000).total_bytes
        );
    }
}
