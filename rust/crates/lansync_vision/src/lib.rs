//! Компьютерное зрение LAN Sync v2.0 (этап 5): метрики качества изображения,
//! дедупликация серий, инкрементальный DBSCAN (cosine 0.62), NMS IoU 0.4,
//! L2-нормализация и план производных (WebP/AVIF 360px, video preview 4s).
//!
//! Инференс-адаптеры (`ort`/DirectML/CUDA, SCRFD, ArcFace, SigLIP, FFmpeg)
//! подключаются следующим слоем; здесь — детерминированные алгоритмы на
//! байтах без тяжёлых зависимостей.

#![forbid(unsafe_code)]

pub mod dbscan;
pub mod dedupe;
pub mod derivatives;
pub mod nms;
pub mod quality;

pub use dbscan::{
    AddResult, ClusterId, DbscanConfig, IncrementalDbscan, DEFAULT_COSINE_THRESHOLD,
    DEFAULT_MIN_SAMPLES,
};
pub use dedupe::{
    ahash64, dhash64, group_series, hamming_distance, histogram_intersection, is_series_duplicate,
    luminance_histogram, perceptual_distance, series_similarity, vhash64, SeriesThresholds,
};
pub use derivatives::{
    plan_derivatives, thumbnail_dimensions, DerivativeFormat, DerivativeKind, DerivativeSpec,
    MediaKind, AVIF_QUALITY, THUMB_MAX_DIM_PX, VIDEO_PREVIEW_SECS, WEBP_QUALITY,
};
pub use nms::{iou, nms, nms_default, BBox, Detection, NMS_IOU_THRESHOLD};
pub use quality::{
    EyeFeatures, GrayImage, QualityReport, BLUR_THRESHOLD, DARK_MEAN_THRESHOLD,
    DARK_PIXEL_THRESHOLD, DARK_RATIO_THRESHOLD,
};

/// L2-нормализация вектора (f64-накопление). Нулевой вектор → ошибка.
pub fn l2_normalize(vector: &[f32]) -> Result<Vec<f32>, VisionError> {
    if vector.is_empty() {
        return Err(VisionError::EmptyVector);
    }
    if vector.iter().any(|v| !v.is_finite()) {
        return Err(VisionError::NonFinite);
    }
    let norm_sq: f64 = vector.iter().map(|v| (*v as f64) * (*v as f64)).sum();
    if norm_sq == 0.0 {
        return Err(VisionError::ZeroNorm);
    }
    let norm = norm_sq.sqrt();
    Ok(vector.iter().map(|v| (*v as f64 / norm) as f32).collect())
}

/// Ошибки модуля зрения.
#[derive(Debug, Clone, thiserror::Error, PartialEq)]
pub enum VisionError {
    #[error("некорректные размеры изображения {width}x{height} для {pixels} пикселей")]
    InvalidImage {
        width: usize,
        height: usize,
        pixels: usize,
    },
    #[error("пустое изображение")]
    EmptyImage,
    #[error("пустой вектор")]
    EmptyVector,
    #[error("нулевая норма вектора")]
    ZeroNorm,
    #[error("несовпадение размерности эмбеддингов: {0} и {1}")]
    DimMismatch(usize, usize),
    #[error("нечисловое значение (NaN/Inf)")]
    NonFinite,
    #[error("некорректный параметр: {0}")]
    InvalidParam(String),
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn l2_normalize_basics() {
        let n = l2_normalize(&[3.0, 4.0]).unwrap();
        assert!((n[0] - 0.6).abs() < 1e-6);
        assert!((n[1] - 0.8).abs() < 1e-6);
        let norm: f32 = n.iter().map(|v| v * v).sum::<f32>().sqrt();
        assert!((norm - 1.0).abs() < 1e-6);
        assert!(matches!(l2_normalize(&[]), Err(VisionError::EmptyVector)));
        assert!(matches!(
            l2_normalize(&[0.0, 0.0]),
            Err(VisionError::ZeroNorm)
        ));
        assert!(matches!(
            l2_normalize(&[f32::NAN, 1.0]),
            Err(VisionError::NonFinite)
        ));
    }
}
