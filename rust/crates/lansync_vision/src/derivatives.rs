//! План производных медиа: WebP 360px q75, AVIF 360px q60, видео-превью 4 с.

use crate::VisionError;

/// Максимальная сторона превью: 360 px.
pub const THUMB_MAX_DIM_PX: u32 = 360;
/// Качество WebP-превью.
pub const WEBP_QUALITY: u8 = 75;
/// Качество AVIF-превью.
pub const AVIF_QUALITY: u8 = 60;
/// Длительность видео-превью: 4 секунды.
pub const VIDEO_PREVIEW_SECS: u32 = 4;

/// Тип исходного медиа.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MediaKind {
    Image {
        width: u32,
        height: u32,
    },
    Video {
        width: u32,
        height: u32,
        duration_ms: u64,
    },
}

/// Формат производной.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DerivativeFormat {
    Webp,
    Avif,
    Mp4,
}

impl DerivativeFormat {
    pub fn extension(self) -> &'static str {
        match self {
            Self::Webp => "webp",
            Self::Avif => "avif",
            Self::Mp4 => "mp4",
        }
    }
}

/// Вид производной.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DerivativeKind {
    /// Статичное превью 360px (изображение или постер видео).
    Thumbnail,
    /// Короткий видео-клип для анимированного превью.
    VideoPreview,
}

/// Описание одной производной.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DerivativeSpec {
    pub kind: DerivativeKind,
    pub format: DerivativeFormat,
    /// Максимальная сторона в пикселях (для превью).
    pub max_dimension_px: Option<u32>,
    /// Итоговые размеры с сохранением пропорций (без апскейла).
    pub target_width: u32,
    pub target_height: u32,
    /// Качество кодека (WebP/AVIF), для видео — `None`.
    pub quality: Option<u8>,
    /// Длительность клипа (секунды), для превью — `None`.
    pub duration_secs: Option<u32>,
    /// Суффикс имени файла.
    pub filename_suffix: String,
}

/// Размеры превью с сохранением пропорций; изображения меньше лимита не
/// увеличиваются. Возвращает ошибку для нулевых/некорректных размеров.
pub fn thumbnail_dimensions(
    width: u32,
    height: u32,
    max_side: u32,
) -> Result<(u32, u32), VisionError> {
    if width == 0 || height == 0 {
        return Err(VisionError::InvalidParam(
            "ширина и высота должны быть > 0".into(),
        ));
    }
    if max_side == 0 {
        return Err(VisionError::InvalidParam(
            "максимальная сторона должна быть > 0".into(),
        ));
    }
    let longest = width.max(height);
    if longest <= max_side {
        return Ok((width, height));
    }
    let scale = f64::from(max_side) / f64::from(longest);
    let w = ((f64::from(width) * scale).round() as u32).max(1);
    let h = ((f64::from(height) * scale).round() as u32).max(1);
    Ok((w.min(max_side), h.min(max_side)))
}

fn thumb_spec(
    format: DerivativeFormat,
    quality: u8,
    width: u32,
    height: u32,
) -> Result<DerivativeSpec, VisionError> {
    let (target_width, target_height) = thumbnail_dimensions(width, height, THUMB_MAX_DIM_PX)?;
    Ok(DerivativeSpec {
        kind: DerivativeKind::Thumbnail,
        format,
        max_dimension_px: Some(THUMB_MAX_DIM_PX),
        target_width,
        target_height,
        quality: Some(quality),
        duration_secs: None,
        filename_suffix: format!("_w{THUMB_MAX_DIM_PX}_q{quality}.{}", format.extension()),
    })
}

/// Построить план производных для медиа.
///
/// * Изображение → WebP 360px q75 + AVIF 360px q60.
/// * Видео → WebP/AVIF постеры 360px + видео-превью (до 4 с, но не длиннее
///   исходного видео).
pub fn plan_derivatives(kind: MediaKind) -> Result<Vec<DerivativeSpec>, VisionError> {
    match kind {
        MediaKind::Image { width, height } => Ok(vec![
            thumb_spec(DerivativeFormat::Webp, WEBP_QUALITY, width, height)?,
            thumb_spec(DerivativeFormat::Avif, AVIF_QUALITY, width, height)?,
        ]),
        MediaKind::Video {
            width,
            height,
            duration_ms,
        } => {
            if duration_ms == 0 {
                return Err(VisionError::InvalidParam(
                    "длительность видео должна быть > 0".into(),
                ));
            }
            let (target_width, target_height) =
                thumbnail_dimensions(width, height, THUMB_MAX_DIM_PX)?;
            let actual_secs = duration_ms.div_ceil(1000).max(1) as u32;
            let preview_secs = actual_secs.min(VIDEO_PREVIEW_SECS);
            Ok(vec![
                thumb_spec(DerivativeFormat::Webp, WEBP_QUALITY, width, height)?,
                thumb_spec(DerivativeFormat::Avif, AVIF_QUALITY, width, height)?,
                DerivativeSpec {
                    kind: DerivativeKind::VideoPreview,
                    format: DerivativeFormat::Mp4,
                    max_dimension_px: Some(THUMB_MAX_DIM_PX),
                    target_width,
                    target_height,
                    quality: None,
                    duration_secs: Some(preview_secs),
                    filename_suffix: format!("_preview{preview_secs}s.{}.mp4", THUMB_MAX_DIM_PX),
                },
            ])
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn thumbnail_dimensions_keep_aspect_and_do_not_upscale() {
        assert_eq!(thumbnail_dimensions(1920, 1080, 360).unwrap(), (360, 203));
        assert_eq!(thumbnail_dimensions(1080, 1920, 360).unwrap(), (203, 360));
        assert_eq!(thumbnail_dimensions(4000, 4000, 360).unwrap(), (360, 360));
        assert_eq!(thumbnail_dimensions(100, 50, 360).unwrap(), (100, 50));
        assert_eq!(thumbnail_dimensions(360, 200, 360).unwrap(), (360, 200));
        assert_eq!(thumbnail_dimensions(361, 1, 360).unwrap(), (360, 1));
        assert!(thumbnail_dimensions(0, 100, 360).is_err());
        assert!(thumbnail_dimensions(100, 0, 360).is_err());
        assert!(thumbnail_dimensions(100, 100, 0).is_err());
    }

    #[test]
    fn image_plan_webp_q75_and_avif_q60() {
        let plan = plan_derivatives(MediaKind::Image {
            width: 1920,
            height: 1080,
        })
        .unwrap();
        assert_eq!(plan.len(), 2);
        let webp = &plan[0];
        assert_eq!(webp.kind, DerivativeKind::Thumbnail);
        assert_eq!(webp.format, DerivativeFormat::Webp);
        assert_eq!(webp.quality, Some(75));
        assert_eq!(webp.max_dimension_px, Some(360));
        assert_eq!((webp.target_width, webp.target_height), (360, 203));
        assert_eq!(webp.filename_suffix, "_w360_q75.webp");
        assert_eq!(webp.duration_secs, None);

        let avif = &plan[1];
        assert_eq!(avif.format, DerivativeFormat::Avif);
        assert_eq!(avif.quality, Some(60));
        assert_eq!(avif.filename_suffix, "_w360_q60.avif");
        assert_eq!(WEBP_QUALITY, 75);
        assert_eq!(AVIF_QUALITY, 60);
        assert_eq!(THUMB_MAX_DIM_PX, 360);
        assert!(plan_derivatives(MediaKind::Image {
            width: 0,
            height: 10
        })
        .is_err());
    }

    #[test]
    fn video_plan_posters_and_4s_preview() {
        let plan = plan_derivatives(MediaKind::Video {
            width: 3840,
            height: 2160,
            duration_ms: 60_000,
        })
        .unwrap();
        assert_eq!(plan.len(), 3);
        assert_eq!(plan[0].format, DerivativeFormat::Webp);
        assert_eq!(plan[1].format, DerivativeFormat::Avif);
        let preview = &plan[2];
        assert_eq!(preview.kind, DerivativeKind::VideoPreview);
        assert_eq!(preview.format, DerivativeFormat::Mp4);
        assert_eq!(preview.duration_secs, Some(4));
        assert_eq!((preview.target_width, preview.target_height), (360, 203));
        assert_eq!(preview.quality, None);
        assert_eq!(preview.filename_suffix, "_preview4s.360.mp4");
        assert_eq!(VIDEO_PREVIEW_SECS, 4);

        // Короткое видео — превью не длиннее исходника.
        let short = plan_derivatives(MediaKind::Video {
            width: 720,
            height: 1280,
            duration_ms: 1_500,
        })
        .unwrap();
        assert_eq!(short[2].duration_secs, Some(2));
        let exact = plan_derivatives(MediaKind::Video {
            width: 720,
            height: 1280,
            duration_ms: 4_000,
        })
        .unwrap();
        assert_eq!(exact[2].duration_secs, Some(4));
        assert!(plan_derivatives(MediaKind::Video {
            width: 720,
            height: 1280,
            duration_ms: 0
        })
        .is_err());
        assert!(plan_derivatives(MediaKind::Video {
            width: 0,
            height: 1280,
            duration_ms: 1000
        })
        .is_err());
    }
}
