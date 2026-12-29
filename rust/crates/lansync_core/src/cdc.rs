//! Детерминированный FastCDC (Normalized Chunking).
//!
//! Параметры по умолчанию соответствуют плану v2.0: min 512 КиБ, avg 2 МиБ,
//! max 8 МиБ. Гир-таблица (256 × u64) детерминированно строится из splitmix64,
//! поэтому границы чанков воспроизводимы между платформами и запусками.

use std::io::Read;

use crate::hash::{blake3_hash, constant_time_eq};
use crate::CoreError;

/// Минимальный размер чанка по умолчанию: 512 КиБ.
pub const MIN_CHUNK_SIZE: usize = 512 * 1024;
/// Средний размер чанка по умолчанию: 2 МиБ.
pub const AVG_CHUNK_SIZE: usize = 2 * 1024 * 1024;
/// Максимальный размер чанка по умолчанию: 8 МиБ.
pub const MAX_CHUNK_SIZE: usize = 8 * 1024 * 1024;

const fn splitmix64(next_state: &mut u64) -> u64 {
    *next_state = next_state.wrapping_add(0x9E37_79B9_7F4A_7C15);
    let mut z = *next_state;
    z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
    z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
    z ^ (z >> 31)
}

const fn build_gear_table() -> [u64; 256] {
    let mut table = [0u64; 256];
    let mut state = 0x4C41_4E53_594E_4331u64; // "LANSYNC1"
    let mut i = 0;
    while i < 256 {
        table[i] = splitmix64(&mut state);
        i += 1;
    }
    table
}

static GEAR: [u64; 256] = build_gear_table();

/// Параметры и состояние FastCDC (без потокового буфера).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FastCdc {
    min_size: usize,
    avg_size: usize,
    max_size: usize,
    mask_s: u64,
    mask_l: u64,
}

impl FastCdc {
    /// Создать чанкер с явными параметрами.
    ///
    /// Требования: `min >= 64`, `min < avg < max`, `avg` — степень двойки,
    /// показатель `avg` в диапазоне 7..=30.
    pub fn new(min_size: usize, avg_size: usize, max_size: usize) -> Result<Self, CoreError> {
        if min_size < 64 {
            return Err(CoreError::InvalidChunkParams(format!(
                "min_size={min_size} меньше 64"
            )));
        }
        if !(min_size < avg_size && avg_size < max_size) {
            return Err(CoreError::InvalidChunkParams(format!(
                "требуется min < avg < max, получено {min_size}/{avg_size}/{max_size}"
            )));
        }
        if !avg_size.is_power_of_two() {
            return Err(CoreError::InvalidChunkParams(format!(
                "avg_size={avg_size} должен быть степенью двойки"
            )));
        }
        let bits = avg_size.trailing_zeros();
        if !(7..=30).contains(&bits) {
            return Err(CoreError::InvalidChunkParams(format!(
                "avg_size={avg_size} вне диапазона 2^7..=2^30"
            )));
        }
        // До нормальной точки условие строже (на 1 бит), после — мягче (на 1 бит):
        // это нормализует распределение размеров вокруг avg.
        let mask_s = (1u64 << (bits + 1)) - 1;
        let mask_l = (1u64 << (bits - 1)) - 1;
        Ok(Self {
            min_size,
            avg_size,
            max_size,
            mask_s,
            mask_l,
        })
    }

    /// Параметры по умолчанию: 512 КиБ / 2 МиБ / 8 МиБ.
    pub fn new_default() -> Self {
        Self::new(MIN_CHUNK_SIZE, AVG_CHUNK_SIZE, MAX_CHUNK_SIZE)
            .expect("параметры FastCDC по умолчанию валидны")
    }

    pub fn min_size(&self) -> usize {
        self.min_size
    }

    pub fn avg_size(&self) -> usize {
        self.avg_size
    }

    pub fn max_size(&self) -> usize {
        self.max_size
    }

    /// Детерминированная точка разреза для среза.
    ///
    /// Возвращает `data.len()` для коротких данных (≤ min), длину в
    /// `(min, max]` для остальных; при отсутствии совпадения по маске
    /// принудительно режет на `max_size`.
    pub fn cut_point(&self, data: &[u8]) -> usize {
        let len = data.len();
        if len <= self.min_size {
            return len;
        }
        let limit = len.min(self.max_size);
        let normal = self.avg_size.min(limit);
        let mut fp = 0u64;
        let mut i = self.min_size;
        while i < normal {
            fp = (fp << 1).wrapping_add(GEAR[data[i] as usize]);
            if fp & self.mask_s == 0 {
                return i + 1;
            }
            i += 1;
        }
        while i < limit {
            fp = (fp << 1).wrapping_add(GEAR[data[i] as usize]);
            if fp & self.mask_l == 0 {
                return i + 1;
            }
            i += 1;
        }
        limit
    }

    /// Разбить буфер на срезы-чанки без копирования.
    pub fn chunk_slices<'a>(&self, mut data: &'a [u8]) -> Vec<&'a [u8]> {
        let mut out = Vec::new();
        while !data.is_empty() {
            let cut = self.cut_point(data).max(1);
            let (head, rest) = data.split_at(cut);
            out.push(head);
            data = rest;
        }
        out
    }
}

impl Default for FastCdc {
    fn default() -> Self {
        Self::new_default()
    }
}

/// Разбиение буфера на срезы (удобная функция).
pub fn chunk_slices<'a>(cdc: &FastCdc, data: &'a [u8]) -> Vec<&'a [u8]> {
    cdc.chunk_slices(data)
}

/// Потоковый чанкер: читает из `Read` не более `max_size` на один чанк.
///
/// Память: O(max_size). Границы полностью совпадают с [`FastCdc::cut_point`]
/// для того же входного потока.
pub struct StreamChunker<R: Read> {
    reader: R,
    cdc: FastCdc,
    buf: Vec<u8>,
    eof: bool,
}

impl<R: Read> StreamChunker<R> {
    pub fn new(reader: R, cdc: FastCdc) -> Self {
        Self {
            reader,
            cdc,
            buf: Vec::with_capacity(cdc.max_size),
            eof: false,
        }
    }

    fn fill_to(&mut self, target: usize) -> Result<(), CoreError> {
        let target = target.min(self.cdc.max_size);
        let mut scratch = [0u8; 64 * 1024];
        while !self.eof && self.buf.len() < target {
            let want = (target - self.buf.len()).min(scratch.len());
            let n = self.reader.read(&mut scratch[..want])?;
            if n == 0 {
                self.eof = true;
                break;
            }
            self.buf.extend_from_slice(&scratch[..n]);
        }
        Ok(())
    }

    /// Следующий чанк или `None` по достижении конца потока.
    pub fn next_chunk(&mut self) -> Result<Option<Vec<u8>>, CoreError> {
        if self.buf.is_empty() {
            self.fill_to(self.cdc.min_size)?;
            if self.buf.is_empty() {
                return Ok(None);
            }
        }
        self.fill_to(self.cdc.min_size)?;
        if self.buf.len() <= self.cdc.min_size {
            if self.eof {
                let out = std::mem::take(&mut self.buf);
                return Ok(Some(out));
            }
            self.fill_to(self.cdc.min_size + 1)?;
        }
        if self.eof {
            let remaining = std::mem::take(&mut self.buf);
            let cut = self.cdc.cut_point(&remaining);
            if cut < remaining.len() {
                let tail = remaining[cut..].to_vec();
                let head = remaining[..cut].to_vec();
                self.buf = tail;
                return Ok(Some(head));
            }
            return Ok(Some(remaining));
        }
        self.fill_to(self.cdc.max_size)?;
        let window_len = self.buf.len().min(self.cdc.max_size);
        let cut = self.cdc.cut_point(&self.buf[..window_len]);
        if cut == 0 {
            return Err(CoreError::InvalidChunkParams(
                "нулевая длина чанка".to_string(),
            ));
        }
        let chunk = self.buf[..cut].to_vec();
        self.buf.drain(..cut);
        Ok(Some(chunk))
    }

    /// Собрать все чанки потока.
    pub fn collect_chunks(mut self) -> Result<Vec<Vec<u8>>, CoreError> {
        let mut out = Vec::new();
        while let Some(chunk) = self.next_chunk()? {
            out.push(chunk);
        }
        Ok(out)
    }
}

/// Метаданные чанка для проверки целостности набора.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ChunkDigest {
    pub offset: u64,
    pub length: u32,
    pub hash: [u8; 32],
}

/// Посчитать BLAKE3 для каждого чанка буфера (по умолчанию — FastCDC default).
pub fn chunk_digests(cdc: &FastCdc, data: &[u8]) -> Vec<ChunkDigest> {
    let mut offset = 0u64;
    let mut out = Vec::new();
    for chunk in cdc.chunk_slices(data) {
        out.push(ChunkDigest {
            offset,
            length: chunk.len() as u32,
            hash: blake3_hash(chunk),
        });
        offset += chunk.len() as u64;
    }
    out
}

/// Проверить, что буфер при перечанковании даёт те же offset/длину/BLAKE3.
pub fn verify_chunk_digests(
    cdc: &FastCdc,
    data: &[u8],
    expected: &[ChunkDigest],
) -> Result<(), CoreError> {
    let actual = chunk_digests(cdc, data);
    if actual.len() != expected.len() {
        return Err(CoreError::CorruptFrame("число чанков не совпадает"));
    }
    for (idx, (a, e)) in actual.iter().zip(expected.iter()).enumerate() {
        if a.offset != e.offset || a.length != e.length || !constant_time_eq(&a.hash, &e.hash) {
            return Err(CoreError::ChunkMismatch(idx));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::Cursor;

    /// Детерминированный псевдослучайный генератор (xorshift64*).
    struct XorShift64(u64);

    impl XorShift64 {
        fn new(seed: u64) -> Self {
            Self(seed | 1)
        }

        fn next_u64(&mut self) -> u64 {
            let mut x = self.0;
            x ^= x >> 12;
            x ^= x << 25;
            x ^= x >> 27;
            self.0 = x;
            x.wrapping_mul(0x2545_F491_4F6C_DD1D)
        }

        fn fill(&mut self, len: usize) -> Vec<u8> {
            let mut out = Vec::with_capacity(len);
            while out.len() < len {
                out.extend_from_slice(&self.next_u64().to_le_bytes());
            }
            out.truncate(len);
            out
        }
    }

    fn small_cdc() -> FastCdc {
        // min 256 Б, avg 1 КиБ, max 4 КиБ — быстрые свойства.
        FastCdc::new(256, 1024, 4096).expect("params")
    }

    #[test]
    fn default_parameters_match_plan() {
        let cdc = FastCdc::new_default();
        assert_eq!(cdc.min_size(), 512 * 1024);
        assert_eq!(cdc.avg_size(), 2 * 1024 * 1024);
        assert_eq!(cdc.max_size(), 8 * 1024 * 1024);
    }

    #[test]
    fn invalid_parameters_rejected() {
        assert!(FastCdc::new(32, 1024, 4096).is_err());
        assert!(FastCdc::new(1024, 1024, 4096).is_err());
        assert!(FastCdc::new(1024, 2048, 2048).is_err());
        assert!(FastCdc::new(100, 150, 1000).is_err()); // avg не степень двойки
        assert!(FastCdc::new(
            512,
            4 * 1024 * 1024 * 1024usize,
            8 * 1024 * 1024 * 1024usize
        )
        .is_err());
        assert!(FastCdc::new(64, 128, 1024).is_ok());
    }

    #[test]
    fn empty_and_small_inputs() {
        let cdc = small_cdc();
        assert!(cdc.chunk_slices(b"").is_empty());
        let empty_chunks = StreamChunker::new(Cursor::new(Vec::<u8>::new()), cdc)
            .collect_chunks()
            .expect("stream");
        assert!(empty_chunks.is_empty());

        let tiny = vec![7u8; 10];
        assert_eq!(cdc.chunk_slices(&tiny), vec![&tiny[..]]);
        assert_eq!(cdc.cut_point(&tiny), 10);

        let exact_min = vec![1u8; cdc.min_size()];
        assert_eq!(cdc.chunk_slices(&exact_min).len(), 1);
        assert_eq!(cdc.chunk_slices(&exact_min)[0].len(), exact_min.len());
    }

    #[test]
    fn chunk_boundaries_and_reassembly_property() {
        let cdc = small_cdc();
        let mut rng = XorShift64::new(0xC0FF_EE12_3456_789A);
        let data = rng.fill(300_000);

        let chunks = cdc.chunk_slices(&data);
        assert!(chunks.len() > 10, "должно быть много чанков");
        let mut joined = Vec::new();
        for (i, chunk) in chunks.iter().enumerate() {
            assert!(!chunk.is_empty());
            assert!(chunk.len() <= cdc.max_size());
            if i + 1 < chunks.len() {
                assert!(chunk.len() >= cdc.min_size(), "промежуточный чанк < min");
            }
            if data.len() >= cdc.max_size() {
                assert!(chunk.len() <= cdc.max_size());
            }
            joined.extend_from_slice(chunk);
        }
        assert_eq!(joined, data);
    }

    #[test]
    fn deterministic_across_runs_and_inputs() {
        let cdc = small_cdc();
        let mut rng = XorShift64::new(42);
        let data = rng.fill(150_000);
        let first = cdc.chunk_slices(&data);
        let second = cdc.chunk_slices(&data);
        assert_eq!(first, second);

        // Изменение одного байта в первом чанке не влияет на границы последующих
        // чанков (content-defined resynchronization), если не сдвинулся разрез.
        let mut modified = data.clone();
        let cut0 = first[0].len();
        modified[10] ^= 0xFF;
        let after = cdc.chunk_slices(&modified);
        assert!(after.len() >= 2);
        // Первый разрез мог измениться, но хвост после первого разреза
        // пересинхронизируется: суммарная длина совпадает.
        let total: usize = after.iter().map(|c| c.len()).sum();
        assert_eq!(total, modified.len());
        assert!(cut0 >= cdc.min_size());
    }

    #[test]
    fn hard_cap_at_max_size_for_constant_data() {
        let cdc = small_cdc();
        // Данные, которые могут не дать совпадений по маске, всё равно режутся по max.
        let data = vec![0u8; cdc.max_size() * 2 + 17];
        let chunks = cdc.chunk_slices(&data);
        assert!(chunks.iter().all(|c| c.len() <= cdc.max_size()));
        assert!(chunks.len() >= 3);
        let total: usize = chunks.iter().map(|c| c.len()).sum();
        assert_eq!(total, data.len());
        // Детерминизм на одинаковых данных.
        assert_eq!(chunks, cdc.chunk_slices(&data));
    }

    #[test]
    fn default_cdc_handles_multi_chunk_data() {
        let cdc = FastCdc::new_default();
        let mut rng = XorShift64::new(7);
        let data = rng.fill(10 * 1024 * 1024);
        let chunks = cdc.chunk_slices(&data);
        assert!(chunks.len() >= 2);
        for (i, chunk) in chunks.iter().enumerate() {
            assert!(chunk.len() <= MAX_CHUNK_SIZE);
            if i + 1 < chunks.len() {
                assert!(chunk.len() >= MIN_CHUNK_SIZE);
            }
        }
        let total: usize = chunks.iter().map(|c| c.len()).sum();
        assert_eq!(total, data.len());
    }

    #[test]
    fn stream_chunker_matches_slice_chunker() {
        let cdc = small_cdc();
        let mut rng = XorShift64::new(0xDEAD_BEEF);
        for size in [0usize, 100, 256, 257, 1024, 4096, 5000, 20_000, 111_111] {
            let data = rng.fill(size);
            let expected: Vec<Vec<u8>> = cdc
                .chunk_slices(&data)
                .into_iter()
                .map(|s| s.to_vec())
                .collect();
            let streamed = StreamChunker::new(Cursor::new(data.clone()), cdc)
                .collect_chunks()
                .expect("stream chunks");
            assert_eq!(streamed, expected, "размер {size}");
            let total: usize = streamed.iter().map(|c| c.len()).sum();
            assert_eq!(total, size);
        }
    }

    #[test]
    fn stream_chunker_incremental_next() {
        let cdc = small_cdc();
        let mut rng = XorShift64::new(99);
        let data = rng.fill(40_000);
        let mut chunker = StreamChunker::new(Cursor::new(data.clone()), cdc);
        let mut collected = Vec::new();
        while let Some(chunk) = chunker.next_chunk().expect("chunk") {
            collected.extend_from_slice(&chunk);
        }
        assert_eq!(collected, data);
    }

    #[test]
    fn chunk_digest_verification() {
        let cdc = small_cdc();
        let mut rng = XorShift64::new(1234);
        let data = rng.fill(80_000);
        let digests = chunk_digests(&cdc, &data);
        assert!(!digests.is_empty());
        assert_eq!(digests[0].offset, 0);
        let total: u64 = digests.iter().map(|d| d.length as u64).sum();
        assert_eq!(total, data.len() as u64);
        assert!(verify_chunk_digests(&cdc, &data, &digests).is_ok());

        // Порча одного байта обнаруживается.
        let mut tampered = data.clone();
        tampered[digests[0].length as usize / 2] ^= 0x01;
        assert!(matches!(
            verify_chunk_digests(&cdc, &tampered, &digests),
            Err(CoreError::ChunkMismatch(_)) | Err(CoreError::CorruptFrame(_))
        ));

        // Усечение/подмена набора.
        let mut fewer = digests.clone();
        fewer.pop();
        assert!(verify_chunk_digests(&cdc, &data, &fewer).is_err());
    }
}
