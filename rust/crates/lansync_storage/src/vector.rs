//! Квантование векторов: полный int8 (1 байт/изм.) и компактный Packed2
//! (2 бита/изм., 128/192 байта для 512/768 измерений), L2-нормализация и
//! косинусная близость.

use crate::StorageError;

/// Размерность CLIP-эмбеддинга (компактный вариант).
pub const CLIP_DIM_512: usize = 512;
/// Размерность CLIP-эмбеддинга (большой вариант).
pub const CLIP_DIM_768: usize = 768;
/// Полный int8 для 512 измерений.
pub const INT8_BYTES_512: usize = CLIP_DIM_512;
/// Полный int8 для 768 измерений.
pub const INT8_BYTES_768: usize = CLIP_DIM_768;
/// Компактный Packed2 для 512 измерений (2 бита × 512 / 8).
pub const PACKED2_BYTES_512: usize = CLIP_DIM_512 / 4;
/// Компактный Packed2 для 768 измерений.
pub const PACKED2_BYTES_768: usize = CLIP_DIM_768 / 4;

/// Максимальная поддерживаемая размерность (защита от злоупотреблений).
pub const MAX_DIM: usize = 65_536;

/// Уровни 2-битной палитры, интерпретируемые как int8-коды.
pub const PACKED2_LEVELS: [f32; 4] = [-3.0, -1.0, 1.0, 3.0];

fn validate_vector(vector: &[f32]) -> Result<(), StorageError> {
    if vector.is_empty() {
        return Err(StorageError::EmptyVector);
    }
    if vector.len() > MAX_DIM {
        return Err(StorageError::InvalidDim(vector.len()));
    }
    if vector.iter().any(|v| !v.is_finite()) {
        return Err(StorageError::NonFinite);
    }
    Ok(())
}

/// Результат симметричного int8-квантования.
#[derive(Debug, Clone, PartialEq)]
pub struct QuantizedInt8 {
    pub dim: usize,
    pub scale: f32,
    pub values: Vec<i8>,
}

impl QuantizedInt8 {
    /// Квантовать `f32`-вектор: `q = round(v / scale)`, `scale = max|v| / 127`.
    pub fn quantize(vector: &[f32]) -> Result<Self, StorageError> {
        let (values, scale) = quantize_int8(vector)?;
        Ok(Self {
            dim: vector.len(),
            scale,
            values,
        })
    }

    /// Восстановить `f32`-вектор.
    pub fn dequantize(&self) -> Vec<f32> {
        dequantize_int8(&self.values, self.scale)
    }

    /// Байты int8-кодов (1 байт на измерение).
    pub fn to_bytes(&self) -> Vec<u8> {
        self.values.iter().map(|v| *v as u8).collect()
    }

    /// Собрать из размерности, scale и байтов кодов.
    pub fn from_bytes(dim: usize, scale: f32, bytes: &[u8]) -> Result<Self, StorageError> {
        if dim == 0 || dim > MAX_DIM {
            return Err(StorageError::InvalidDim(dim));
        }
        if bytes.len() != dim {
            return Err(StorageError::CorruptRecord(format!(
                "int8 payload: ожидалось {dim} байт, получено {}",
                bytes.len()
            )));
        }
        if !scale.is_finite() {
            return Err(StorageError::NonFinite);
        }
        let values = bytes.iter().map(|b| *b as i8).collect();
        Ok(Self { dim, scale, values })
    }
}

/// Симметричное int8-квантование: возвращает `(коды, scale)`.
///
/// Нулевой вектор даёт все нули и `scale = 0.0`.
pub fn quantize_int8(vector: &[f32]) -> Result<(Vec<i8>, f32), StorageError> {
    validate_vector(vector)?;
    let max_abs = vector.iter().fold(0.0f32, |acc, v| acc.max(v.abs()));
    if max_abs == 0.0 {
        return Ok((vec![0i8; vector.len()], 0.0));
    }
    let scale = max_abs / 127.0;
    let codes = vector
        .iter()
        .map(|v| (v / scale).round().clamp(-127.0, 127.0) as i8)
        .collect();
    Ok((codes, scale))
}

/// Деквантование int8-кодов: `q * scale`.
pub fn dequantize_int8(values: &[i8], scale: f32) -> Vec<f32> {
    values.iter().map(|v| (*v as f32) * scale).collect()
}

/// Компактный вектор: 2 бита на измерение (4 кода в байте), int8-палитра
/// уровней `[-3, -1, 1, 3]` и общий `f32` scale.
#[derive(Debug, Clone, PartialEq)]
pub struct Packed2Vector {
    dim: usize,
    scale: f32,
    codes: Vec<u8>,
}

impl Packed2Vector {
    /// Квантовать вектор в 2-битный компактный формат.
    pub fn quantize(vector: &[f32]) -> Result<Self, StorageError> {
        validate_vector(vector)?;
        let dim = vector.len();
        let max_abs = vector.iter().fold(0.0f32, |acc, v| acc.max(v.abs()));
        if max_abs == 0.0 {
            return Ok(Self {
                dim,
                scale: 0.0,
                codes: vec![0u8; dim.div_ceil(4)],
            });
        }
        let scale = max_abs / 3.0;
        let mut codes = vec![0u8; dim.div_ceil(4)];
        for (i, v) in vector.iter().enumerate() {
            let t = (v / scale).clamp(-3.0, 3.0);
            // Ближайший уровень палитры: границы -2, 0, 2.
            let code: u8 = if t <= -2.0 {
                0 // -3
            } else if t < 0.0 {
                1 // -1
            } else if t < 2.0 {
                2 // 1
            } else {
                3 // 3
            };
            let byte_idx = i / 4;
            let shift = (i % 4) * 2;
            codes[byte_idx] |= code << shift;
        }
        Ok(Self { dim, scale, codes })
    }

    /// Восстановить приближённый `f32`-вектор.
    pub fn dequantize(&self) -> Vec<f32> {
        let mut out = Vec::with_capacity(self.dim);
        for i in 0..self.dim {
            let code = (self.codes[i / 4] >> ((i % 4) * 2)) & 0b11;
            out.push(PACKED2_LEVELS[code as usize] * self.scale);
        }
        out
    }

    pub fn dim(&self) -> usize {
        self.dim
    }

    pub fn scale(&self) -> f32 {
        self.scale
    }

    pub fn as_bytes(&self) -> &[u8] {
        &self.codes
    }

    pub fn byte_len(&self) -> usize {
        self.codes.len()
    }

    /// Собрать из размерности, scale и упакованных байтов с проверками.
    pub fn from_parts(dim: usize, scale: f32, codes: &[u8]) -> Result<Self, StorageError> {
        if dim == 0 || dim > MAX_DIM {
            return Err(StorageError::InvalidDim(dim));
        }
        if !scale.is_finite() || scale < 0.0 {
            return Err(StorageError::NonFinite);
        }
        let expected = dim.div_ceil(4);
        if codes.len() != expected {
            return Err(StorageError::CorruptRecord(format!(
                "packed2 payload: ожидалось {expected} байт для dim={dim}, получено {}",
                codes.len()
            )));
        }
        // Неиспользуемые старшие биты последнего байта должны быть нулевыми.
        let used_in_last = dim % 4;
        if used_in_last != 0 {
            let mask = !((1u8 << (used_in_last * 2)) - 1);
            if codes[expected - 1] & mask != 0 {
                return Err(StorageError::CorruptRecord(
                    "packed2: ненулевые неиспользуемые биты".to_string(),
                ));
            }
        }
        Ok(Self {
            dim,
            scale,
            codes: codes.to_vec(),
        })
    }
}

/// Евклидова L2-норма.
pub fn l2_norm(vector: &[f32]) -> f32 {
    let sum: f64 = vector.iter().map(|v| (*v as f64) * (*v as f64)).sum();
    sum.sqrt() as f32
}

/// L2-нормализация. Нулевой вектор → ошибка `ZeroNorm`.
pub fn l2_normalize(vector: &[f32]) -> Result<Vec<f32>, StorageError> {
    validate_vector(vector)?;
    let norm = l2_norm(vector);
    if norm == 0.0 || !norm.is_finite() {
        return Err(StorageError::ZeroNorm);
    }
    Ok(vector.iter().map(|v| *v / norm).collect())
}

/// Косинусная близость (f64-накопление). Для нулевого вектора — `0.0`.
pub fn cosine_similarity(a: &[f32], b: &[f32]) -> Result<f32, StorageError> {
    validate_vector(a)?;
    validate_vector(b)?;
    if a.len() != b.len() {
        return Err(StorageError::DimMismatch(a.len(), b.len()));
    }
    let mut dot = 0.0f64;
    let mut na = 0.0f64;
    let mut nb = 0.0f64;
    for (x, y) in a.iter().zip(b.iter()) {
        let x = *x as f64;
        let y = *y as f64;
        dot += x * y;
        na += x * x;
        nb += y * y;
    }
    if na == 0.0 || nb == 0.0 {
        return Ok(0.0);
    }
    Ok((dot / (na.sqrt() * nb.sqrt())) as f32)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn lcg_vector(dim: usize, seed: u64) -> Vec<f32> {
        let mut state = seed.wrapping_mul(6364136223846793005).wrapping_add(1);
        let mut out = Vec::with_capacity(dim);
        for _ in 0..dim {
            state = state
                .wrapping_mul(6364136223846793005)
                .wrapping_add(1442695040888963407);
            let unit = ((state >> 11) as f64) / ((1u64 << 53) as f64); // [0,1)
            out.push((unit * 2.0 - 1.0) as f32);
        }
        out
    }

    #[test]
    fn compact_sizes_match_budget_requirement() {
        let v512 = lcg_vector(512, 1);
        let p512 = Packed2Vector::quantize(&v512).expect("pack 512");
        assert_eq!(p512.byte_len(), 128);
        assert_eq!(PACKED2_BYTES_512, 128);

        let v768 = lcg_vector(768, 2);
        let p768 = Packed2Vector::quantize(&v768).expect("pack 768");
        assert_eq!(p768.byte_len(), 192);
        assert_eq!(PACKED2_BYTES_768, 192);

        let q512 = QuantizedInt8::quantize(&v512).expect("q512");
        assert_eq!(q512.to_bytes().len(), 512);
        assert_eq!(INT8_BYTES_512, 512);
        let q768 = QuantizedInt8::quantize(&v768).expect("q768");
        assert_eq!(q768.to_bytes().len(), 768);
        assert_eq!(INT8_BYTES_768, 768);
    }

    #[test]
    fn int8_roundtrip_close_and_zero_vector() {
        let v = lcg_vector(768, 7);
        let q = QuantizedInt8::quantize(&v).expect("quantize");
        assert_eq!(q.dim, 768);
        assert_eq!(q.values.len(), 768);
        assert!(q.values.iter().any(|c| *c == 127 || *c == -127));
        let restored = q.dequantize();
        let cos = cosine_similarity(&v, &restored).expect("cosine");
        assert!(cos > 0.9999, "cos={cos}");
        let max_err = v
            .iter()
            .zip(restored.iter())
            .map(|(a, b)| (a - b).abs())
            .fold(0.0f32, f32::max);
        assert!(max_err <= q.scale * 0.5 + 1e-5, "max_err={max_err}");

        let zeros = vec![0.0f32; 512];
        let (codes, scale) = quantize_int8(&zeros).expect("zero quantize");
        assert_eq!(scale, 0.0);
        assert!(codes.iter().all(|c| *c == 0));
        assert!(dequantize_int8(&codes, scale).iter().all(|v| *v == 0.0));
    }

    #[test]
    fn int8_from_bytes_validates() {
        let q = QuantizedInt8::from_bytes(4, 0.5, &[0, 1, 255, 127]).expect("from bytes");
        assert_eq!(q.values, vec![0, 1, -1, 127]);
        assert!(QuantizedInt8::from_bytes(0, 1.0, &[]).is_err());
        assert!(QuantizedInt8::from_bytes(4, 1.0, &[1, 2]).is_err());
        assert!(QuantizedInt8::from_bytes(4, f32::NAN, &[1, 2, 3, 4]).is_err());
    }

    #[test]
    fn packed2_roundtrip_preserves_cosine() {
        let v = lcg_vector(512, 42);
        let packed = Packed2Vector::quantize(&v).expect("pack");
        assert_eq!(packed.dim(), 512);
        assert_eq!(
            packed.scale(),
            v.iter().fold(0.0f32, |a, b| a.max(b.abs())) / 3.0
        );
        let restored = packed.dequantize();
        let cos = cosine_similarity(&v, &restored).expect("cosine");
        assert!(cos > 0.85, "cos={cos}");
        // Повторная упаковка из байтов даёт тот же результат.
        let rebuilt =
            Packed2Vector::from_parts(512, packed.scale(), packed.as_bytes()).expect("rebuilt");
        assert_eq!(rebuilt, packed);
    }

    #[test]
    fn packed2_zero_vector_and_errors() {
        let zeros = vec![0.0f32; 768];
        let packed = Packed2Vector::quantize(&zeros).expect("pack zeros");
        assert_eq!(packed.byte_len(), 192);
        assert_eq!(packed.scale(), 0.0);
        assert!(packed.dequantize().iter().all(|v| *v == 0.0));

        assert!(matches!(
            Packed2Vector::quantize(&[]),
            Err(StorageError::EmptyVector)
        ));
        assert!(matches!(
            Packed2Vector::quantize(&[f32::NAN, 1.0]),
            Err(StorageError::NonFinite)
        ));
        assert!(matches!(
            Packed2Vector::from_parts(512, 1.0, &[0u8; 127]),
            Err(StorageError::CorruptRecord(_))
        ));
        assert!(matches!(
            Packed2Vector::from_parts(512, -1.0, &[0u8; 128]),
            Err(StorageError::NonFinite)
        ));
        // Ненулевые неиспользуемые биты для dim=5 (последний байт использует 2 бита).
        let bad = [0u8, 0b1000_0000];
        assert!(matches!(
            Packed2Vector::from_parts(5, 1.0, &bad),
            Err(StorageError::CorruptRecord(_))
        ));
    }

    #[test]
    fn packed2_odd_dimensions_roundtrip() {
        for dim in [1usize, 2, 3, 4, 5, 7, 13] {
            let v = lcg_vector(dim, dim as u64 + 100);
            let packed = Packed2Vector::quantize(&v).expect("pack");
            assert_eq!(packed.byte_len(), dim.div_ceil(4));
            let rebuilt =
                Packed2Vector::from_parts(dim, packed.scale(), packed.as_bytes()).expect("rebuilt");
            assert_eq!(rebuilt.dequantize(), packed.dequantize());
        }
    }

    #[test]
    fn l2_normalize_and_norm() {
        assert!((l2_norm(&[3.0, 4.0]) - 5.0).abs() < 1e-6);
        let n = l2_normalize(&[3.0, 4.0]).expect("normalize");
        assert!((n[0] - 0.6).abs() < 1e-6);
        assert!((n[1] - 0.8).abs() < 1e-6);
        assert!((l2_norm(&n) - 1.0).abs() < 1e-6);
        assert!(matches!(
            l2_normalize(&[0.0, 0.0]),
            Err(StorageError::ZeroNorm)
        ));
        assert!(matches!(l2_normalize(&[]), Err(StorageError::EmptyVector)));
    }

    #[test]
    fn cosine_basics_and_errors() {
        let a = [1.0, 0.0, 0.0];
        let b = [0.0, 1.0, 0.0];
        assert!(cosine_similarity(&a, &a).unwrap() > 0.9999);
        assert!(cosine_similarity(&a, &b).unwrap().abs() < 1e-6);
        assert!((cosine_similarity(&a, &[-2.0, 0.0, 0.0]).unwrap() + 1.0).abs() < 1e-6);
        // Масштаб не влияет на косинус.
        assert!((cosine_similarity(&[1.0, 2.0], &[10.0, 20.0]).unwrap() - 1.0).abs() < 1e-6);
        // Нулевой вектор — 0.0.
        assert_eq!(cosine_similarity(&[0.0, 0.0], &[1.0, 2.0]).unwrap(), 0.0);
        assert!(matches!(
            cosine_similarity(&[1.0, 2.0], &[1.0]),
            Err(StorageError::DimMismatch(2, 1))
        ));
        assert!(matches!(
            cosine_similarity(&[f32::INFINITY], &[1.0]),
            Err(StorageError::NonFinite)
        ));
    }

    #[test]
    fn int8_quantization_preserves_ranking() {
        // Квантованный поиск должен находить ближайший вектор.
        let base = lcg_vector(512, 11);
        let mut near = base.clone();
        near[0] += 0.05;
        let other = lcg_vector(512, 99);
        let q_base = QuantizedInt8::quantize(&base).unwrap();
        let q_near = QuantizedInt8::quantize(&near).unwrap();
        let q_other = QuantizedInt8::quantize(&other).unwrap();
        let s_near = cosine_similarity(&q_base.dequantize(), &q_near.dequantize()).unwrap();
        let s_other = cosine_similarity(&q_base.dequantize(), &q_other.dequantize()).unwrap();
        assert!(s_near > s_other + 0.3, "{s_near} vs {s_other}");
    }
}
