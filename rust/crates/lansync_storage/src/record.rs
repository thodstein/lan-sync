//! Версионированный бинарный формат записи вектора `LSV1`.
//!
//! ```text
//! offset  size  поле
//! 0       4     magic "LSV1"
//! 4       2     version u16 LE (1)
//! 6       1     encoding u8 (0=f32, 1=int8, 2=packed2)
//! 7       4     dim u32 LE
//! 11      8     id u64 LE
//! 19      4     scale f32 LE
//! 23      4     payload_len u32 LE
//! 27      N     payload
//! 27+N    32    blake3(header || payload)
//! ```

use blake3::Hasher;

use crate::vector::{Packed2Vector, QuantizedInt8};
use crate::StorageError;

/// Магия записи.
pub const RECORD_MAGIC: &[u8; 4] = b"LSV1";
/// Текущая версия формата.
pub const RECORD_VERSION: u16 = 1;
/// Длина заголовка записи.
pub const HEADER_LEN: usize = 27;
/// Длина контрольной суммы BLAKE3.
pub const CHECKSUM_LEN: usize = 32;
const MAX_DIM: usize = 65_536;

/// Кодировка payload записи.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u8)]
pub enum VectorEncoding {
    F32 = 0,
    Int8 = 1,
    Packed2 = 2,
}

impl VectorEncoding {
    pub fn from_u8(value: u8) -> Result<Self, StorageError> {
        match value {
            0 => Ok(Self::F32),
            1 => Ok(Self::Int8),
            2 => Ok(Self::Packed2),
            other => Err(StorageError::CorruptRecord(format!(
                "неизвестная кодировка payload: {other}"
            ))),
        }
    }

    /// Ожидаемая длина payload для размерности.
    pub fn payload_len(self, dim: usize) -> usize {
        match self {
            Self::F32 => dim * 4,
            Self::Int8 => dim,
            Self::Packed2 => dim.div_ceil(4),
        }
    }
}

/// Запись вектора для хранения/передачи.
#[derive(Debug, Clone, PartialEq)]
pub struct VectorRecord {
    pub id: u64,
    pub dim: usize,
    pub encoding: VectorEncoding,
    pub scale: f32,
    pub payload: Vec<u8>,
}

impl VectorRecord {
    pub fn from_f32(id: u64, vector: &[f32]) -> Result<Self, StorageError> {
        if vector.is_empty() {
            return Err(StorageError::EmptyVector);
        }
        if vector.len() > MAX_DIM {
            return Err(StorageError::InvalidDim(vector.len()));
        }
        if vector.iter().any(|v| !v.is_finite()) {
            return Err(StorageError::NonFinite);
        }
        let mut payload = Vec::with_capacity(vector.len() * 4);
        for v in vector {
            payload.extend_from_slice(&v.to_le_bytes());
        }
        Ok(Self {
            id,
            dim: vector.len(),
            encoding: VectorEncoding::F32,
            scale: 1.0,
            payload,
        })
    }

    pub fn from_quantized_int8(id: u64, q: &QuantizedInt8) -> Self {
        Self {
            id,
            dim: q.dim,
            encoding: VectorEncoding::Int8,
            scale: q.scale,
            payload: q.to_bytes(),
        }
    }

    pub fn from_packed2(id: u64, packed: &Packed2Vector) -> Self {
        Self {
            id,
            dim: packed.dim(),
            encoding: VectorEncoding::Packed2,
            scale: packed.scale(),
            payload: packed.as_bytes().to_vec(),
        }
    }

    /// Сериализовать запись с контрольной суммой.
    pub fn encode(&self) -> Result<Vec<u8>, StorageError> {
        self.validate()?;
        let payload_len = u32::try_from(self.payload.len())
            .map_err(|_| StorageError::InvalidDim(self.payload.len()))?;
        let mut out = Vec::with_capacity(HEADER_LEN + self.payload.len() + CHECKSUM_LEN);
        out.extend_from_slice(RECORD_MAGIC);
        out.extend_from_slice(&RECORD_VERSION.to_le_bytes());
        out.push(self.encoding as u8);
        out.extend_from_slice(&(self.dim as u32).to_le_bytes());
        out.extend_from_slice(&self.id.to_le_bytes());
        out.extend_from_slice(&self.scale.to_le_bytes());
        out.extend_from_slice(&payload_len.to_le_bytes());
        out.extend_from_slice(&self.payload);
        let checksum = blake3::hash(&out);
        out.extend_from_slice(checksum.as_bytes());
        Ok(out)
    }

    /// Разобрать запись, проверив магию, версию, размеры и контрольную сумму.
    pub fn decode(bytes: &[u8]) -> Result<Self, StorageError> {
        if bytes.len() < HEADER_LEN + CHECKSUM_LEN {
            return Err(StorageError::CorruptRecord(format!(
                "запись короче минимального размера: {} байт",
                bytes.len()
            )));
        }
        if &bytes[..4] != RECORD_MAGIC {
            return Err(StorageError::CorruptRecord("неверная магия записи".into()));
        }
        let version = u16::from_le_bytes([bytes[4], bytes[5]]);
        if version != RECORD_VERSION {
            return Err(StorageError::UnsupportedVersion(version));
        }
        let encoding = VectorEncoding::from_u8(bytes[6])?;
        let dim = u32::from_le_bytes([bytes[7], bytes[8], bytes[9], bytes[10]]) as usize;
        let id = u64::from_le_bytes(bytes[11..19].try_into().expect("8 байт id"));
        let scale = f32::from_le_bytes(bytes[19..23].try_into().expect("4 байта scale"));
        let payload_len =
            u32::from_le_bytes(bytes[23..27].try_into().expect("4 байта длины")) as usize;

        let expected_total = HEADER_LEN
            .checked_add(payload_len)
            .and_then(|v| v.checked_add(CHECKSUM_LEN))
            .ok_or_else(|| StorageError::CorruptRecord("переполнение длины записи".into()))?;
        if bytes.len() != expected_total {
            return Err(StorageError::CorruptRecord(format!(
                "длина записи {} не совпадает с ожидаемой {expected_total}",
                bytes.len()
            )));
        }
        let content = &bytes[..HEADER_LEN + payload_len];
        let stored_checksum = &bytes[HEADER_LEN + payload_len..];
        let actual_checksum = blake3::hash(content);
        if !crate::record::constant_time_eq(actual_checksum.as_bytes(), stored_checksum) {
            return Err(StorageError::ChecksumMismatch);
        }
        let record = Self {
            id,
            dim,
            encoding,
            scale,
            payload: bytes[HEADER_LEN..HEADER_LEN + payload_len].to_vec(),
        };
        record.validate()?;
        Ok(record)
    }

    /// Проверка инвариантов записи.
    pub fn validate(&self) -> Result<(), StorageError> {
        if self.dim == 0 || self.dim > MAX_DIM {
            return Err(StorageError::InvalidDim(self.dim));
        }
        if !self.scale.is_finite() {
            return Err(StorageError::NonFinite);
        }
        if self.encoding == VectorEncoding::Packed2 && self.scale < 0.0 {
            return Err(StorageError::NonFinite);
        }
        let expected = self.encoding.payload_len(self.dim);
        if self.payload.len() != expected {
            return Err(StorageError::CorruptRecord(format!(
                "длина payload {} не соответствует {:?} dim={} (ожидалось {expected})",
                self.payload.len(),
                self.encoding,
                self.dim
            )));
        }
        Ok(())
    }

    /// Декодировать в `f32`-вектор.
    pub fn to_f32(&self) -> Result<Vec<f32>, StorageError> {
        self.validate()?;
        match self.encoding {
            VectorEncoding::F32 => {
                let mut out = Vec::with_capacity(self.dim);
                for chunk in self.payload.as_chunks::<4>().0 {
                    out.push(f32::from_le_bytes(*chunk));
                }
                Ok(out)
            }
            VectorEncoding::Int8 => {
                let q = QuantizedInt8::from_bytes(self.dim, self.scale, &self.payload)?;
                Ok(q.dequantize())
            }
            VectorEncoding::Packed2 => {
                let p = Packed2Vector::from_parts(self.dim, self.scale, &self.payload)?;
                Ok(p.dequantize())
            }
        }
    }
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    if a.len() != b.len() {
        return false;
    }
    let mut diff = 0u8;
    for (x, y) in a.iter().zip(b.iter()) {
        diff |= x ^ y;
    }
    diff == 0
}

/// Потоковый хеш записи (для будущих батчей) — считает BLAKE3 заголовка и payload.
pub fn record_checksum(header_with_payload: &[u8]) -> [u8; 32] {
    let mut hasher = Hasher::new();
    hasher.update(header_with_payload);
    *hasher.finalize().as_bytes()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn f32_record_roundtrip_and_layout() {
        let vector = vec![0.5f32, -0.25, 1.0, 0.0];
        let record = VectorRecord::from_f32(42, &vector).expect("record");
        let bytes = record.encode().expect("encode");
        assert_eq!(&bytes[..4], RECORD_MAGIC);
        assert_eq!(u16::from_le_bytes([bytes[4], bytes[5]]), RECORD_VERSION);
        assert_eq!(bytes[6], VectorEncoding::F32 as u8);
        assert_eq!(bytes.len(), HEADER_LEN + 16 + CHECKSUM_LEN);
        let decoded = VectorRecord::decode(&bytes).expect("decode");
        assert_eq!(decoded, record);
        assert_eq!(decoded.to_f32().expect("f32"), vector);
        assert_eq!(
            record_checksum(&bytes[..HEADER_LEN + 16]),
            *blake3::hash(&bytes[..HEADER_LEN + 16]).as_bytes()
        );
    }

    #[test]
    fn int8_and_packed2_records_have_expected_sizes() {
        let v512: Vec<f32> = (0..512).map(|i| ((i as f32) - 256.0) / 256.0).collect();
        let q = QuantizedInt8::quantize(&v512).unwrap();
        let rec_i8 = VectorRecord::from_quantized_int8(1, &q);
        let bytes = rec_i8.encode().unwrap();
        assert_eq!(rec_i8.payload.len(), 512);
        assert_eq!(bytes.len(), HEADER_LEN + 512 + CHECKSUM_LEN);
        let dec = VectorRecord::decode(&bytes).unwrap();
        assert_eq!(dec.encoding, VectorEncoding::Int8);
        assert_eq!(dec.to_f32().unwrap().len(), 512);

        let p = Packed2Vector::quantize(&v512).unwrap();
        let rec_p = VectorRecord::from_packed2(2, &p);
        let bytes = rec_p.encode().unwrap();
        assert_eq!(rec_p.payload.len(), 128);
        assert_eq!(bytes.len(), HEADER_LEN + 128 + CHECKSUM_LEN);
        let dec = VectorRecord::decode(&bytes).unwrap();
        assert_eq!(dec.encoding, VectorEncoding::Packed2);
        assert_eq!(dec.dim, 512);
        assert_eq!(dec.to_f32().unwrap(), p.dequantize());

        let v768: Vec<f32> = (0..768).map(|i| ((i as f32) - 384.0) / 384.0).collect();
        let p768 = Packed2Vector::quantize(&v768).unwrap();
        let rec = VectorRecord::from_packed2(3, &p768);
        let bytes = rec.encode().unwrap();
        assert_eq!(rec.payload.len(), 192);
        assert_eq!(
            VectorRecord::decode(&bytes)
                .unwrap()
                .to_f32()
                .unwrap()
                .len(),
            768
        );
    }

    #[test]
    fn corruption_cases_are_detected() {
        let record = VectorRecord::from_f32(7, &[1.0, 2.0, 3.0, 4.0]).unwrap();
        let bytes = record.encode().unwrap();

        // Магия.
        let mut bad = bytes.clone();
        bad[0] = b'X';
        assert!(matches!(
            VectorRecord::decode(&bad),
            Err(StorageError::CorruptRecord(_))
        ));
        // Версия.
        let mut bad = bytes.clone();
        bad[4] = 2;
        assert!(matches!(
            VectorRecord::decode(&bad),
            Err(StorageError::UnsupportedVersion(2))
        ));
        // Кодировка.
        let mut bad = bytes.clone();
        bad[6] = 9;
        let err = VectorRecord::decode(&bad).unwrap_err();
        assert!(matches!(err, StorageError::CorruptRecord(_)));
        // Порча payload → контрольная сумма.
        let mut bad = bytes.clone();
        bad[HEADER_LEN + 1] ^= 0x01;
        assert!(matches!(
            VectorRecord::decode(&bad),
            Err(StorageError::ChecksumMismatch)
        ));
        // Порча контрольной суммы.
        let mut bad = bytes.clone();
        let last = bad.len() - 1;
        bad[last] ^= 0xFF;
        assert!(matches!(
            VectorRecord::decode(&bad),
            Err(StorageError::ChecksumMismatch)
        ));
        // Обрезание.
        assert!(matches!(
            VectorRecord::decode(&bytes[..bytes.len() - 1]),
            Err(StorageError::CorruptRecord(_))
        ));
        // Лишний байт.
        let mut bad = bytes.clone();
        bad.push(0);
        assert!(matches!(
            VectorRecord::decode(&bad),
            Err(StorageError::CorruptRecord(_))
        ));
        // Слишком короткая запись.
        assert!(matches!(
            VectorRecord::decode(&bytes[..10]),
            Err(StorageError::CorruptRecord(_))
        ));
    }

    #[test]
    fn inconsistent_header_with_valid_checksum_is_rejected() {
        // Подменяем dim в заголовке и пересчитываем checksum: запись всё равно
        // должна быть отклонена из-за несоответствия payload.
        let record = VectorRecord::from_f32(1, &[1.0, 2.0]).unwrap();
        let mut bytes = record.encode().unwrap();
        bytes[7..11].copy_from_slice(&(3u32).to_le_bytes());
        let content_len = bytes.len() - CHECKSUM_LEN;
        let checksum = blake3::hash(&bytes[..content_len]);
        bytes[content_len..].copy_from_slice(checksum.as_bytes());
        let err = VectorRecord::decode(&bytes).unwrap_err();
        assert!(matches!(err, StorageError::CorruptRecord(_)));
    }

    #[test]
    fn encode_validation_errors() {
        let rec = VectorRecord {
            id: 1,
            dim: 4,
            encoding: VectorEncoding::Int8,
            scale: 1.0,
            payload: vec![1, 2],
        };
        assert!(matches!(rec.encode(), Err(StorageError::CorruptRecord(_))));

        let rec = VectorRecord {
            id: 1,
            dim: 0,
            encoding: VectorEncoding::Int8,
            scale: 1.0,
            payload: vec![],
        };
        assert!(matches!(rec.encode(), Err(StorageError::InvalidDim(0))));

        let rec = VectorRecord {
            id: 1,
            dim: 2,
            encoding: VectorEncoding::Packed2,
            scale: -1.0,
            payload: vec![0],
        };
        assert!(matches!(rec.encode(), Err(StorageError::NonFinite)));

        assert!(VectorRecord::from_f32(1, &[f32::NAN]).is_err());
        assert!(VectorRecord::from_f32(1, &[]).is_err());
        assert!(VectorRecord::from_f32(1, &vec![0.0; MAX_DIM + 1]).is_err());
    }
}
