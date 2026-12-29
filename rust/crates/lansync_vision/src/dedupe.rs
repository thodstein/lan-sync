//! Дедупликация серий: перцептивный dHash (9×8 → 64 бита) и гистограмма
//! яркости (16 бинов) на байтах grayscale-изображения.

use crate::quality::GrayImage;

/// Порог Хэмминга для dHash по умолчанию.
pub const DEFAULT_MAX_HAMMING: u32 = 6;
/// Порог комбинированной схожести для отнесения к серии.
pub const DEFAULT_MIN_SIMILARITY: f32 = 0.90;
const HIST_BINS: usize = 16;

/// Пороги дедупликации серий.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SeriesThresholds {
    /// Максимальное расстояние Хэмминга dHash, при котором кадры считаются
    /// дубликатами/серией.
    pub max_hamming: u32,
    /// Минимальная комбинированная схожесть `0.8*perceptual + 0.2*hist`.
    pub min_similarity: f32,
}

impl Default for SeriesThresholds {
    fn default() -> Self {
        Self {
            max_hamming: DEFAULT_MAX_HAMMING,
            min_similarity: DEFAULT_MIN_SIMILARITY,
        }
    }
}

/// Усреднить изображение в сетку `out_w × out_h` (box filter).
fn downsample_grid(image: &GrayImage, out_w: usize, out_h: usize) -> Vec<f32> {
    let w = image.width();
    let h = image.height();
    let mut grid = Vec::with_capacity(out_w * out_h);
    for gy in 0..out_h {
        let y0 = gy * h / out_h;
        let y1 = (((gy + 1) * h) / out_h).max(y0 + 1).min(h);
        for gx in 0..out_w {
            let x0 = gx * w / out_w;
            let x1 = (((gx + 1) * w) / out_w).max(x0 + 1).min(w);
            let mut sum = 0u64;
            let mut count = 0u64;
            for y in y0..y1 {
                for x in x0..x1 {
                    sum += u64::from(image.pixel(x, y));
                    count += 1;
                }
            }
            grid.push(if count == 0 {
                0.0
            } else {
                sum as f32 / count as f32
            });
        }
    }
    grid
}

/// Перцептивный difference hash 64 бита: градиент яркости по горизонтали
/// на сетке 9×8. Детерминирован и инвариантен к небольшому сдвигу яркости.
pub fn dhash64(image: &GrayImage) -> u64 {
    let grid = downsample_grid(image, 9, 8);
    let mut hash = 0u64;
    let mut bit = 0u32;
    for y in 0..8 {
        for x in 0..8 {
            let left = grid[y * 9 + x];
            let right = grid[y * 9 + x + 1];
            if left > right {
                hash |= 1u64 << bit;
            }
            bit += 1;
        }
    }
    hash
}

/// Вертикальный difference hash 64 бита (сетка 8×9): дополняет `dhash64`,
/// чтобы различать изображения с чистым вертикальным и горизонтальным
/// градиентом (у которых горизонтальный dHash вырожден).
pub fn vhash64(image: &GrayImage) -> u64 {
    let grid = downsample_grid(image, 8, 9);
    let mut hash = 0u64;
    let mut bit = 0u32;
    for y in 0..8 {
        for x in 0..8 {
            let top = grid[y * 8 + x];
            let bottom = grid[(y + 1) * 8 + x];
            if top > bottom {
                hash |= 1u64 << bit;
            }
            bit += 1;
        }
    }
    hash
}

/// Average hash 64 бита: сетка 8×8, бит = яркость ячейки выше среднего по
/// кадру. Инвариантен к сдвигу яркости и различает направление градиента.
pub fn ahash64(image: &GrayImage) -> u64 {
    let grid = downsample_grid(image, 8, 8);
    let mean = grid.iter().sum::<f32>() / grid.len() as f32;
    let mut hash = 0u64;
    for (bit, value) in grid.iter().enumerate() {
        if *value > mean {
            hash |= 1u64 << bit;
        }
    }
    hash
}

/// Расстояние Хэмминга между двумя 64-битными хэшами.
pub fn hamming_distance(a: u64, b: u64) -> u32 {
    (a ^ b).count_ones()
}

/// Суммарное расстояние по трём перцептивным хэшам (0..=192):
/// горизонтальный dHash + вертикальный dHash + average hash.
pub fn perceptual_distance(a: &GrayImage, b: &GrayImage) -> u32 {
    hamming_distance(dhash64(a), dhash64(b))
        + hamming_distance(vhash64(a), vhash64(b))
        + hamming_distance(ahash64(a), ahash64(b))
}

/// Нормализованная 16-бинная гистограмма яркости (сумма = 1.0).
pub fn luminance_histogram(image: &GrayImage) -> [f32; HIST_BINS] {
    let mut counts = [0u64; HIST_BINS];
    for p in image.pixels() {
        let bin = (usize::from(*p) * HIST_BINS / 256).min(HIST_BINS - 1);
        counts[bin] += 1;
    }
    let total: u64 = counts.iter().sum();
    let mut hist = [0.0f32; HIST_BINS];
    if total > 0 {
        for (slot, count) in hist.iter_mut().zip(counts.iter()) {
            *slot = *count as f32 / total as f32;
        }
    }
    hist
}

/// Пересечение гистограмм (сумма минимумов) в диапазоне 0..=1.
pub fn histogram_intersection(a: &[f32; HIST_BINS], b: &[f32; HIST_BINS]) -> f32 {
    let mut sum = 0.0f32;
    for i in 0..HIST_BINS {
        let x = if a[i].is_finite() { a[i].max(0.0) } else { 0.0 };
        let y = if b[i].is_finite() { b[i].max(0.0) } else { 0.0 };
        sum += x.min(y);
    }
    sum.clamp(0.0, 1.0)
}

/// Комбинированная схожесть кадров: 0.8 × (три перцептивных хэша) +
/// 0.2 × гистограмма яркости. Гистограмма имеет меньший вес, чтобы два
/// разных изображения с одинаковым распределением яркости не считались
/// серией.
pub fn series_similarity(a: &GrayImage, b: &GrayImage) -> f32 {
    let dist = perceptual_distance(a, b);
    let hash_sim = 1.0 - dist as f32 / 192.0;
    let hist_sim = histogram_intersection(&luminance_histogram(a), &luminance_histogram(b));
    0.8 * hash_sim + 0.2 * hist_sim
}

/// Считать ли `b` частью серии/дубликатом `a`.
///
/// Кадры считаются серией, если суммарное расстояние трёх перцептивных
/// хэшей не больше `3 × max_hamming`, либо комбинированная схожесть не ниже
/// `min_similarity`.
pub fn is_series_duplicate(a: &GrayImage, b: &GrayImage, thresholds: &SeriesThresholds) -> bool {
    let dist = perceptual_distance(a, b);
    if dist <= thresholds.max_hamming.saturating_mul(3) {
        return true;
    }
    series_similarity(a, b) >= thresholds.min_similarity
}

/// Сгруппировать изображения в серии (жадно, в порядке поступления).
///
/// Каждое изображение сравнивается с представителем (первым элементом) группы;
/// при совпадении добавляется в неё, иначе создаёт новую группу.
pub fn group_series(images: &[GrayImage], thresholds: &SeriesThresholds) -> Vec<Vec<usize>> {
    let mut groups: Vec<Vec<usize>> = Vec::new();
    let mut representatives: Vec<usize> = Vec::new();
    for (idx, image) in images.iter().enumerate() {
        let mut placed = false;
        for (g, rep) in representatives.iter().enumerate() {
            if is_series_duplicate(&images[*rep], image, thresholds) {
                groups[g].push(idx);
                placed = true;
                break;
            }
        }
        if !placed {
            groups.push(vec![idx]);
            representatives.push(idx);
        }
    }
    groups
}

#[cfg(test)]
mod tests {
    use super::*;

    fn pattern(w: usize, h: usize, seed: u32, shift: i32) -> GrayImage {
        let mut px = Vec::with_capacity(w * h);
        let mut state = seed.wrapping_mul(2654435761).wrapping_add(1);
        for y in 0..h {
            for x in 0..w {
                state = state.wrapping_mul(1103515245).wrapping_add(12345);
                let noise = ((state >> 16) % 20) as i32;
                let base = if (x / 4 + y / 4) % 2 == 0 { 190 } else { 60 };
                let v = (base + noise + shift - if x < w / 2 { 0 } else { 40 }).clamp(0, 255) as u8;
                px.push(v);
            }
        }
        GrayImage::new(w, h, px).unwrap()
    }

    fn gradient(w: usize, h: usize, horizontal: bool) -> GrayImage {
        let mut px = Vec::with_capacity(w * h);
        for y in 0..h {
            for x in 0..w {
                let t = if horizontal { x } else { y };
                px.push((t * 255 / (if horizontal { w } else { h }).max(1)) as u8);
            }
        }
        GrayImage::new(w, h, px).unwrap()
    }

    #[test]
    fn dhash_is_deterministic_and_shift_invariant() {
        let a = pattern(64, 64, 1, 0);
        let b = pattern(64, 64, 1, 6);
        assert_eq!(dhash64(&a), dhash64(&a));
        let dist = hamming_distance(dhash64(&a), dhash64(&b));
        assert!(dist <= DEFAULT_MAX_HAMMING, "dist={dist}");
        assert_eq!(hamming_distance(0, 0), 0);
        assert_eq!(hamming_distance(0, u64::MAX), 64);
        assert_eq!(hamming_distance(0b1010, 0b0011), 2);
    }

    #[test]
    fn histogram_properties() {
        let flat = GrayImage::new(8, 8, vec![100; 64]).unwrap();
        let hist = luminance_histogram(&flat);
        let total: f32 = hist.iter().sum();
        assert!((total - 1.0).abs() < 1e-5);
        let bin = 100 * HIST_BINS / 256;
        assert!((hist[bin] - 1.0).abs() < 1e-5);
        assert!((histogram_intersection(&hist, &hist) - 1.0).abs() < 1e-5);
        let bright = GrayImage::new(8, 8, vec![250; 64]).unwrap();
        let hist_bright = luminance_histogram(&bright);
        assert_eq!(histogram_intersection(&hist, &hist_bright), 0.0);
    }

    #[test]
    fn series_detection_identical_and_shifted_vs_different() {
        let thresholds = SeriesThresholds::default();
        let base = pattern(64, 64, 3, 0);
        let bright = pattern(64, 64, 3, 8);
        let other_seed = pattern(64, 64, 4, 0);
        assert_eq!(series_similarity(&base, &base), 1.0);
        assert!(is_series_duplicate(&base, &base, &thresholds));
        assert!(is_series_duplicate(&base, &bright, &thresholds));
        // Сильно отличающееся изображение (другой узор + инверсия).
        let horizontal = gradient(64, 64, true);
        let vertical = gradient(64, 64, false);
        assert!(!is_series_duplicate(&horizontal, &vertical, &thresholds));
        let _ = other_seed;

        // Инверсия яркости меняет все биты dHash.
        let inverted =
            GrayImage::new(64, 64, base.pixels().iter().map(|p| 255 - *p).collect()).unwrap();
        assert_eq!(hamming_distance(dhash64(&base), dhash64(&inverted)), 64);
        assert!(!is_series_duplicate(&base, &inverted, &thresholds));
    }

    #[test]
    fn tiny_images_and_non_standard_aspect() {
        let one = GrayImage::new(1, 1, vec![42]).unwrap();
        let two = GrayImage::new(1, 1, vec![42]).unwrap();
        assert_eq!(dhash64(&one), 0);
        assert!(is_series_duplicate(
            &one,
            &two,
            &SeriesThresholds::default()
        ));
        let wide = gradient(120, 10, true);
        let wide2 = gradient(120, 10, true);
        assert!(is_series_duplicate(
            &wide,
            &wide2,
            &SeriesThresholds::default()
        ));
    }

    #[test]
    fn group_series_burst_grouping() {
        let thresholds = SeriesThresholds::default();
        let burst1 = pattern(48, 48, 10, 0);
        let burst2 = pattern(48, 48, 10, 5);
        let burst3 = pattern(48, 48, 10, -4);
        let other_a = gradient(48, 48, true);
        let other_b = gradient(48, 48, false);
        let images = vec![burst1, other_a, burst2, other_b, burst3];
        let groups = group_series(&images, &thresholds);
        assert_eq!(groups, vec![vec![0, 2, 4], vec![1], vec![3]]);
        // Детерминизм.
        assert_eq!(group_series(&images, &thresholds), groups);
        assert!(group_series(&[], &thresholds).is_empty());
    }
}
