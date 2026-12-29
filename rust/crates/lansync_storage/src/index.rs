//! Точный top-k поиск по косинусной близости (in-memory эталон для
//! `sqlite-vec` и инкрементальных сценариев).

use crate::vector::{cosine_similarity, Packed2Vector};
use crate::StorageError;

/// Вектор с идентификатором.
#[derive(Debug, Clone, PartialEq)]
pub struct IndexedVector {
    pub id: u64,
    pub vector: Vec<f32>,
}

/// Результат поиска: id и косинусная близость.
#[derive(Debug, Clone, PartialEq)]
pub struct SearchHit {
    pub id: u64,
    pub score: f32,
}

/// Точный индекс векторов фиксированной размерности.
#[derive(Debug, Clone)]
pub struct VectorIndex {
    dim: usize,
    entries: Vec<IndexedVector>,
}

impl VectorIndex {
    /// Создать пустой индекс размерности `dim`.
    pub fn new(dim: usize) -> Result<Self, StorageError> {
        if dim == 0 || dim > crate::vector::MAX_DIM {
            return Err(StorageError::InvalidDim(dim));
        }
        Ok(Self {
            dim,
            entries: Vec::new(),
        })
    }

    pub fn dim(&self) -> usize {
        self.dim
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    pub fn entries(&self) -> &[IndexedVector] {
        &self.entries
    }

    /// Добавить вектор; id должен быть уникальным.
    pub fn insert(&mut self, id: u64, vector: &[f32]) -> Result<(), StorageError> {
        if vector.len() != self.dim {
            return Err(StorageError::DimMismatch(self.dim, vector.len()));
        }
        if vector.is_empty() {
            return Err(StorageError::EmptyVector);
        }
        if vector.iter().any(|v| !v.is_finite()) {
            return Err(StorageError::NonFinite);
        }
        if self.entries.iter().any(|e| e.id == id) {
            return Err(StorageError::DuplicateId(id));
        }
        self.entries.push(IndexedVector {
            id,
            vector: vector.to_vec(),
        });
        Ok(())
    }

    /// Удалить вектор по id; возвращает `true`, если запись была.
    pub fn remove(&mut self, id: u64) -> bool {
        let before = self.entries.len();
        self.entries.retain(|e| e.id != id);
        self.entries.len() != before
    }

    /// Точный top-k по косинусной близости.
    ///
    /// Порядок детерминирован: score по убыванию, при равенстве — id по
    /// возрастанию. `k == 0` возвращает пустой список.
    pub fn search_top_k(&self, query: &[f32], k: usize) -> Result<Vec<SearchHit>, StorageError> {
        if query.len() != self.dim {
            return Err(StorageError::DimMismatch(self.dim, query.len()));
        }
        if query.is_empty() {
            return Err(StorageError::EmptyVector);
        }
        if query.iter().any(|v| !v.is_finite()) {
            return Err(StorageError::NonFinite);
        }
        if k == 0 || self.entries.is_empty() {
            return Ok(Vec::new());
        }
        let mut hits = Vec::with_capacity(self.entries.len());
        for entry in &self.entries {
            let score = cosine_similarity(query, &entry.vector)?;
            hits.push(SearchHit {
                id: entry.id,
                score,
            });
        }
        sort_hits(&mut hits);
        hits.truncate(k);
        Ok(hits)
    }
}

fn sort_hits(hits: &mut [SearchHit]) {
    hits.sort_by(|a, b| b.score.total_cmp(&a.score).then_with(|| a.id.cmp(&b.id)));
}

/// Точный top-k по свободному списку векторов.
pub fn search_top_k(
    query: &[f32],
    items: &[(u64, &[f32])],
    k: usize,
) -> Result<Vec<SearchHit>, StorageError> {
    if query.is_empty() {
        return Err(StorageError::EmptyVector);
    }
    if k == 0 || items.is_empty() {
        return Ok(Vec::new());
    }
    let mut hits = Vec::with_capacity(items.len());
    for (id, vector) in items {
        let score = cosine_similarity(query, vector)?;
        hits.push(SearchHit { id: *id, score });
    }
    sort_hits(&mut hits);
    hits.truncate(k);
    Ok(hits)
}

/// Точный top-k по компактным Packed2-векторам (деквантование на лету).
pub fn search_packed(
    query: &[f32],
    items: &[(u64, Packed2Vector)],
    k: usize,
) -> Result<Vec<SearchHit>, StorageError> {
    if query.is_empty() {
        return Err(StorageError::EmptyVector);
    }
    if k == 0 || items.is_empty() {
        return Ok(Vec::new());
    }
    let mut hits = Vec::with_capacity(items.len());
    for (id, packed) in items {
        if packed.dim() != query.len() {
            return Err(StorageError::DimMismatch(query.len(), packed.dim()));
        }
        let score = cosine_similarity(query, &packed.dequantize())?;
        hits.push(SearchHit { id: *id, score });
    }
    sort_hits(&mut hits);
    hits.truncate(k);
    Ok(hits)
}

/// Точный top-k по int8-векторам (деквантование на лету).
pub fn search_int8(
    query: &[f32],
    items: &[(u64, &[i8], f32)],
    k: usize,
) -> Result<Vec<SearchHit>, StorageError> {
    if query.is_empty() {
        return Err(StorageError::EmptyVector);
    }
    if k == 0 || items.is_empty() {
        return Ok(Vec::new());
    }
    let mut hits = Vec::with_capacity(items.len());
    for (id, codes, scale) in items {
        if codes.len() != query.len() {
            return Err(StorageError::DimMismatch(query.len(), codes.len()));
        }
        let restored = crate::vector::dequantize_int8(codes, *scale);
        let score = cosine_similarity(query, &restored)?;
        hits.push(SearchHit { id: *id, score });
    }
    sort_hits(&mut hits);
    hits.truncate(k);
    Ok(hits)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::vector::QuantizedInt8;

    fn unit(dim: usize, pos: usize) -> Vec<f32> {
        let mut v = vec![0.0f32; dim];
        v[pos] = 1.0;
        v
    }

    #[test]
    fn top_k_exact_ordering_and_ties() {
        let mut index = VectorIndex::new(4).expect("index");
        assert!(index.is_empty());
        index.insert(10, &[1.0, 0.0, 0.0, 0.0]).unwrap();
        index.insert(20, &[0.6, 0.8, 0.0, 0.0]).unwrap();
        index.insert(30, &[0.0, 1.0, 0.0, 0.0]).unwrap();
        index.insert(40, &[0.6, 0.8, 0.0, 0.0]).unwrap(); // равен 20

        let query = [1.0, 0.0, 0.0, 0.0];
        let hits = index.search_top_k(&query, 3).expect("search");
        assert_eq!(hits.len(), 3);
        assert_eq!(hits[0].id, 10);
        assert!((hits[0].score - 1.0).abs() < 1e-6);
        // 20 и 40 имеют одинаковый скор: tie-break по id.
        assert_eq!(hits[1].id, 20);
        assert_eq!(hits[2].id, 40);
        assert!((hits[1].score - 0.6).abs() < 1e-5);

        assert!(index.search_top_k(&query, 0).unwrap().is_empty());
        assert_eq!(index.search_top_k(&query, 100).unwrap().len(), 4);
        assert_eq!(index.len(), 4);
        assert_eq!(index.dim(), 4);
    }

    #[test]
    fn top_k_errors_and_remove() {
        let mut index = VectorIndex::new(3).expect("index");
        index.insert(1, &unit(3, 0)).unwrap();
        assert!(matches!(
            index.insert(1, &unit(3, 1)),
            Err(StorageError::DuplicateId(1))
        ));
        assert!(matches!(
            index.insert(2, &[1.0, 2.0]),
            Err(StorageError::DimMismatch(3, 2))
        ));
        assert!(matches!(
            index.search_top_k(&[1.0], 1),
            Err(StorageError::DimMismatch(3, 1))
        ));
        assert!(matches!(
            index.search_top_k(&[f32::NAN, 0.0, 0.0], 1),
            Err(StorageError::NonFinite)
        ));
        assert!(VectorIndex::new(0).is_err());
        assert!(index.remove(1));
        assert!(!index.remove(1));
        assert!(index.is_empty());
    }

    #[test]
    fn free_function_top_k_and_zero_query() {
        let a = unit(3, 0);
        let b = unit(3, 1);
        let items: Vec<(u64, &[f32])> = vec![(7, b.as_slice()), (5, a.as_slice())];
        let hits = search_top_k(&a, &items, 2).unwrap();
        assert_eq!(hits[0].id, 5);
        assert_eq!(hits[1].id, 7);
        // Нулевой запрос даёт 0.0 для всех: порядок по id.
        let zero = [0.0f32; 3];
        let zero_hits = search_top_k(&zero, &items, 2).unwrap();
        assert_eq!(zero_hits[0].id, 5);
        assert_eq!(zero_hits[1].id, 7);
        assert!(search_top_k(&[], &items, 2).is_err());
    }

    #[test]
    fn packed_and_int8_search_match_reasonable_ranking() {
        let rng = |seed: u64| -> Vec<f32> {
            let mut state = seed;
            (0..512)
                .map(|_| {
                    state = state
                        .wrapping_mul(6364136223846793005)
                        .wrapping_add(1442695040888963407);
                    let u = ((state >> 11) as f64) / ((1u64 << 53) as f64);
                    (u * 2.0 - 1.0) as f32
                })
                .collect()
        };
        let base = rng(5);
        let mut close = base.clone();
        close[10] += 0.1;
        let far = rng(999);

        let packed: Vec<(u64, Packed2Vector)> = vec![
            (1, Packed2Vector::quantize(&far).unwrap()),
            (2, Packed2Vector::quantize(&close).unwrap()),
            (3, Packed2Vector::quantize(&base).unwrap()),
        ];
        let hits = search_packed(&base, &packed, 2).unwrap();
        assert_eq!(hits.len(), 2);
        assert!(hits[0].id == 3 || hits[0].id == 2);
        assert!(hits.iter().all(|h| h.id != 1));

        let int8_items: Vec<(u64, QuantizedInt8)> = vec![
            (11, QuantizedInt8::quantize(&far).unwrap()),
            (12, QuantizedInt8::quantize(&base).unwrap()),
        ];
        let refs: Vec<(u64, &[i8], f32)> = int8_items
            .iter()
            .map(|(id, q)| (*id, q.values.as_slice(), q.scale))
            .collect();
        let hits = search_int8(&base, &refs, 1).unwrap();
        assert_eq!(hits[0].id, 12);
        assert!(hits[0].score > 0.99);
    }
}
