//! Метрики качества изображения по grayscale: резкость (Laplacian variance),
//! яркость/доля тёмных пикселей, оценка открытых глаз по переданным признакам.

use crate::VisionError;

/// Порог тёмного пикселя (0..255).
pub const DARK_PIXEL_THRESHOLD: u8 = 40;
/// Порог размытия по Laplacian variance.
pub const BLUR_THRESHOLD: f32 = 100.0;
/// Порог «слишком тёмного» среднего значения яркости.
pub const DARK_MEAN_THRESHOLD: f32 = 50.0;
/// Порог доли тёмных пикселей.
pub const DARK_RATIO_THRESHOLD: f32 = 0.5;
const SHARPNESS_SCALE: f32 = 500.0;

/// Grayscale-изображение (1 байт на пиксель, row-major).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GrayImage {
    width: usize,
    height: usize,
    pixels: Vec<u8>,
}

impl GrayImage {
    /// Создать из буфера; проверяет размеры и длину.
    pub fn new(width: usize, height: usize, pixels: Vec<u8>) -> Result<Self, VisionError> {
        if width == 0 || height == 0 {
            return Err(VisionError::EmptyImage);
        }
        if width.checked_mul(height) != Some(pixels.len()) {
            return Err(VisionError::InvalidImage {
                width,
                height,
                pixels: pixels.len(),
            });
        }
        Ok(Self {
            width,
            height,
            pixels,
        })
    }

    /// Построить grayscale из RGB (BT.601: 0.299R + 0.587G + 0.114B).
    pub fn from_rgb(width: usize, height: usize, rgb: &[u8]) -> Result<Self, VisionError> {
        if width == 0 || height == 0 {
            return Err(VisionError::EmptyImage);
        }
        let expected = width.checked_mul(height).and_then(|n| n.checked_mul(3));
        if expected != Some(rgb.len()) {
            return Err(VisionError::InvalidImage {
                width,
                height,
                pixels: rgb.len(),
            });
        }
        let mut gray = Vec::with_capacity(width * height);
        for px in rgb.as_chunks::<3>().0 {
            let luma =
                0.299 * f32::from(px[0]) + 0.587 * f32::from(px[1]) + 0.114 * f32::from(px[2]);
            gray.push(luma.round().clamp(0.0, 255.0) as u8);
        }
        Self::new(width, height, gray)
    }

    pub fn width(&self) -> usize {
        self.width
    }

    pub fn height(&self) -> usize {
        self.height
    }

    pub fn pixels(&self) -> &[u8] {
        &self.pixels
    }

    pub fn pixel(&self, x: usize, y: usize) -> u8 {
        self.pixels[y * self.width + x]
    }

    /// Дисперсия отклика дискретного лапласиана (4-соседи) по внутренним
    /// пикселям. Для изображений меньше 3×3 — 0.0.
    pub fn laplacian_variance(&self) -> f32 {
        if self.width < 3 || self.height < 3 {
            return 0.0;
        }
        let mut sum = 0.0f64;
        let mut sum_sq = 0.0f64;
        let mut count = 0u64;
        for y in 1..self.height - 1 {
            for x in 1..self.width - 1 {
                let center = f64::from(self.pixel(x, y));
                let lap = f64::from(self.pixel(x - 1, y))
                    + f64::from(self.pixel(x + 1, y))
                    + f64::from(self.pixel(x, y - 1))
                    + f64::from(self.pixel(x, y + 1))
                    - 4.0 * center;
                sum += lap;
                sum_sq += lap * lap;
                count += 1;
            }
        }
        if count == 0 {
            return 0.0;
        }
        let mean = sum / count as f64;
        let variance = (sum_sq / count as f64) - mean * mean;
        variance.max(0.0) as f32
    }

    /// Средняя яркость (0..255).
    pub fn mean_brightness(&self) -> f32 {
        if self.pixels.is_empty() {
            return 0.0;
        }
        let sum: u64 = self.pixels.iter().map(|p| u64::from(*p)).sum();
        (sum as f64 / self.pixels.len() as f64) as f32
    }

    /// Доля пикселей строго ниже `threshold`.
    pub fn dark_pixel_ratio(&self, threshold: u8) -> f32 {
        if self.pixels.is_empty() {
            return 0.0;
        }
        let dark = self.pixels.iter().filter(|p| **p < threshold).count();
        (dark as f64 / self.pixels.len() as f64) as f32
    }

    /// Полный отчёт качества; `eyes` — признаки открытости глаз от
    /// детектора/классификатора (если он запускался).
    pub fn quality_report(&self, eyes: Option<EyeFeatures>) -> Result<QualityReport, VisionError> {
        let sharpness = self.laplacian_variance();
        let mean_brightness = self.mean_brightness();
        let dark_ratio = self.dark_pixel_ratio(DARK_PIXEL_THRESHOLD);
        let eyes_open = match eyes {
            Some(features) => Some(features.openness()?),
            None => None,
        };
        let is_blurry = sharpness < BLUR_THRESHOLD;
        let is_too_dark =
            mean_brightness < DARK_MEAN_THRESHOLD || dark_ratio > DARK_RATIO_THRESHOLD;

        let sharpness_score = (sharpness / SHARPNESS_SCALE).clamp(0.0, 1.0);
        let brightness_score = (1.0 - (mean_brightness - 128.0).abs() / 128.0).clamp(0.0, 1.0);
        let eyes_score = eyes_open.unwrap_or(0.75);
        let mut score = 0.45 * sharpness_score + 0.25 * brightness_score + 0.30 * eyes_score;
        if is_too_dark {
            score *= 0.5;
        }
        if is_blurry {
            score *= 0.75;
        }
        Ok(QualityReport {
            sharpness,
            mean_brightness,
            dark_ratio,
            eyes_open,
            score: score.clamp(0.0, 1.0),
            is_blurry,
            is_too_dark,
        })
    }
}

/// Признаки открытости глаз (по одному score 0..1 на глаз).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct EyeFeatures {
    pub left_open_score: f32,
    pub right_open_score: f32,
}

impl EyeFeatures {
    pub fn new(left_open_score: f32, right_open_score: f32) -> Result<Self, VisionError> {
        if !left_open_score.is_finite() || !right_open_score.is_finite() {
            return Err(VisionError::NonFinite);
        }
        Ok(Self {
            left_open_score,
            right_open_score,
        })
    }

    /// Средняя открытость обоих глаз, приведённая к 0..1.
    pub fn openness(&self) -> Result<f32, VisionError> {
        if !self.left_open_score.is_finite() || !self.right_open_score.is_finite() {
            return Err(VisionError::NonFinite);
        }
        let avg = (self.left_open_score + self.right_open_score) / 2.0;
        Ok(avg.clamp(0.0, 1.0))
    }
}

/// Итоговый отчёт качества кадра.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct QualityReport {
    pub sharpness: f32,
    pub mean_brightness: f32,
    pub dark_ratio: f32,
    pub eyes_open: Option<f32>,
    pub score: f32,
    pub is_blurry: bool,
    pub is_too_dark: bool,
}

#[cfg(test)]
mod tests {
    use super::*;

    fn checkerboard(width: usize, height: usize, cell: usize) -> GrayImage {
        let mut px = Vec::with_capacity(width * height);
        for y in 0..height {
            for x in 0..width {
                let on = ((x / cell) + (y / cell)) % 2 == 0;
                px.push(if on { 230 } else { 25 });
            }
        }
        GrayImage::new(width, height, px).unwrap()
    }

    fn box_blur(img: &GrayImage, radius: usize) -> GrayImage {
        let (w, h) = (img.width(), img.height());
        let mut out = vec![0u8; w * h];
        for y in 0..h {
            for x in 0..w {
                let mut sum = 0u32;
                let mut n = 0u32;
                let y0 = y.saturating_sub(radius);
                let y1 = (y + radius).min(h - 1);
                let x0 = x.saturating_sub(radius);
                let x1 = (x + radius).min(w - 1);
                for yy in y0..=y1 {
                    for xx in x0..=x1 {
                        sum += u32::from(img.pixel(xx, yy));
                        n += 1;
                    }
                }
                out[y * w + x] = (sum / n) as u8;
            }
        }
        GrayImage::new(w, h, out).unwrap()
    }

    #[test]
    fn construction_validation_and_rgb_conversion() {
        assert!(matches!(
            GrayImage::new(0, 10, vec![]),
            Err(VisionError::EmptyImage)
        ));
        assert!(matches!(
            GrayImage::new(2, 2, vec![0; 3]),
            Err(VisionError::InvalidImage { .. })
        ));
        let img = GrayImage::from_rgb(2, 1, &[255, 0, 0, 0, 255, 0]).unwrap();
        assert_eq!(img.pixels().len(), 2);
        // Красный → ~76, зелёный → ~150.
        assert!((i32::from(img.pixel(0, 0)) - 76).abs() <= 1);
        assert!((i32::from(img.pixel(1, 0)) - 150).abs() <= 1);
        assert!(GrayImage::from_rgb(2, 1, &[1, 2, 3]).is_err());
    }

    #[test]
    fn flat_gradient_and_checkerboard_sharpness() {
        let flat = GrayImage::new(16, 16, vec![128; 256]).unwrap();
        assert_eq!(flat.laplacian_variance(), 0.0);
        assert!((flat.mean_brightness() - 128.0).abs() < 1e-3);
        assert_eq!(flat.dark_pixel_ratio(40), 0.0);

        // Линейный градиент имеет нулевой лапласиан внутри (почти).
        let mut grad = Vec::new();
        for _ in 0..16 {
            for x in 0..16 {
                grad.push((x * 16) as u8);
            }
        }
        let gradient = GrayImage::new(16, 16, grad).unwrap();
        assert!(gradient.laplacian_variance() < 1.0);

        let sharp = checkerboard(64, 64, 2);
        let blurred = box_blur(&checkerboard(64, 64, 2), 3);
        let lap_sharp = sharp.laplacian_variance();
        let lap_blurred = blurred.laplacian_variance();
        assert!(lap_sharp > BLUR_THRESHOLD, "sharp={lap_sharp}");
        assert!(lap_blurred < lap_sharp * 0.5, "blurred={lap_blurred}");
    }

    #[test]
    fn small_and_tiny_images() {
        let tiny = GrayImage::new(2, 2, vec![0, 255, 255, 0]).unwrap();
        assert_eq!(tiny.laplacian_variance(), 0.0);
        let one = GrayImage::new(1, 1, vec![10]).unwrap();
        assert_eq!(one.laplacian_variance(), 0.0);
        assert_eq!(one.mean_brightness(), 10.0);
        assert_eq!(one.dark_pixel_ratio(40), 1.0);
    }

    #[test]
    fn brightness_and_dark_ratio_thresholds() {
        let dark = GrayImage::new(10, 10, vec![10; 100]).unwrap();
        assert_eq!(dark.mean_brightness(), 10.0);
        assert_eq!(dark.dark_pixel_ratio(40), 1.0);
        assert_eq!(dark.dark_pixel_ratio(10), 0.0); // строго ниже порога
        let report = dark.quality_report(None).unwrap();
        assert!(report.is_too_dark);
        assert!(report.is_blurry);
        assert!(report.score < 0.5);

        let bright_sharp = checkerboard(32, 32, 2);
        let report = bright_sharp.quality_report(None).unwrap();
        assert!(!report.is_too_dark);
        assert!(!report.is_blurry);
        assert!(report.score > 0.5 && report.score <= 1.0);
        assert!(report.eyes_open.is_none());
    }

    #[test]
    fn dark_ratio_triggers_too_dark_even_with_ok_mean() {
        // Половина пикселей яркая, чуть больше половины — тёмные: среднее
        // может быть ~60, но dark_ratio > 0.5 → is_too_dark.
        let mut px = vec![20u8; 600];
        for p in px.iter_mut().take(250) {
            *p = 120;
        }
        let img = GrayImage::new(30, 20, px).unwrap();
        assert!(img.mean_brightness() > DARK_MEAN_THRESHOLD);
        assert!(img.dark_pixel_ratio(DARK_PIXEL_THRESHOLD) > DARK_RATIO_THRESHOLD);
        assert!(img.quality_report(None).unwrap().is_too_dark);
    }

    #[test]
    fn eye_features_estimation_and_validation() {
        assert!((EyeFeatures::new(1.0, 1.0).unwrap().openness().unwrap() - 1.0).abs() < 1e-6);
        assert!((EyeFeatures::new(0.0, 0.0).unwrap().openness().unwrap() - 0.0).abs() < 1e-6);
        assert!((EyeFeatures::new(0.8, 0.6).unwrap().openness().unwrap() - 0.7).abs() < 1e-6);
        // Значения вне 0..1 клампятся.
        assert_eq!(EyeFeatures::new(2.0, 2.0).unwrap().openness().unwrap(), 1.0);
        assert_eq!(
            EyeFeatures::new(-1.0, -1.0).unwrap().openness().unwrap(),
            0.0
        );
        assert!(matches!(
            EyeFeatures::new(f32::NAN, 0.5),
            Err(VisionError::NonFinite)
        ));
        let fresh = EyeFeatures {
            left_open_score: f32::INFINITY,
            right_open_score: 0.5,
        };
        assert!(fresh.openness().is_err());

        let img = GrayImage::new(16, 16, vec![128; 256]).unwrap();
        let closed = img
            .quality_report(Some(EyeFeatures::new(0.0, 0.0).unwrap()))
            .unwrap();
        let opened = img
            .quality_report(Some(EyeFeatures::new(1.0, 1.0).unwrap()))
            .unwrap();
        assert_eq!(closed.eyes_open, Some(0.0));
        assert_eq!(opened.eyes_open, Some(1.0));
        assert!(opened.score > closed.score);
    }
}
