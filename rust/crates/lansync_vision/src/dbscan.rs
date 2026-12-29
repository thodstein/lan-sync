//! Инкрементальный DBSCAN для ArcFace-эмбеддингов: косинусная близость
//! (порог 0.62 — минимальная косинусная близость соседей; эквивалентно
//! косинусной дистанции ≤ 0.38), кластеры, шум, новые кластеры, слияние.

use std::collections::HashSet;

use crate::{l2_normalize, VisionError};

/// Минимальная косинусная близость соседей по умолчанию (cosine ≥ 0.62).
pub const DEFAULT_COSINE_THRESHOLD: f32 = 0.62;
/// Минимальное число точек в ε-окрестности (включая саму точку).
pub const DEFAULT_MIN_SAMPLES: usize = 3;
/// Допуск сравнения порога (компенсация f32-нормализации).
const THRESHOLD_EPS: f32 = 1e-5;

/// Параметры DBSCAN.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct DbscanConfig {
    pub min_cosine_similarity: f32,
    pub min_samples: usize,
}

impl Default for DbscanConfig {
    fn default() -> Self {
        Self {
            min_cosine_similarity: DEFAULT_COSINE_THRESHOLD,
            min_samples: DEFAULT_MIN_SAMPLES,
        }
    }
}

impl DbscanConfig {
    pub fn validate(&self) -> Result<(), VisionError> {
        if !self.min_cosine_similarity.is_finite()
            || !(-1.0..=1.0).contains(&self.min_cosine_similarity)
        {
            return Err(VisionError::InvalidParam(
                "min_cosine_similarity должен быть в -1..=1".into(),
            ));
        }
        if self.min_samples == 0 || self.min_samples > 1_000 {
            return Err(VisionError::InvalidParam(
                "min_samples должен быть в 1..=1000".into(),
            ));
        }
        Ok(())
    }
}

/// Идентификатор кластера (0-based).
pub type ClusterId = usize;

/// Результат добавления точки.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AddResult {
    pub point_index: usize,
    /// Кластер, в который попала точка (`None` — шум).
    pub cluster: Option<ClusterId>,
    /// Создан ли новый кластер.
    pub created_cluster: bool,
    /// Индексы шумовых точек, ставших частью кластера.
    pub promoted_noise: Vec<usize>,
    /// Кластеры, слитые с целевым (отсортированы).
    pub merged_clusters: Vec<ClusterId>,
}

/// Инкрементальный DBSCAN поверх L2-нормализованных эмбеддингов.
#[derive(Debug, Clone)]
pub struct IncrementalDbscan {
    config: DbscanConfig,
    dim: Option<usize>,
    /// Нормализованные эмбеддинги.
    embeddings: Vec<Vec<f32>>,
    labels: Vec<Option<ClusterId>>,
    next_cluster: ClusterId,
}

impl IncrementalDbscan {
    pub fn new(config: DbscanConfig) -> Result<Self, VisionError> {
        config.validate()?;
        Ok(Self {
            config,
            dim: None,
            embeddings: Vec::new(),
            labels: Vec::new(),
            next_cluster: 0,
        })
    }

    pub fn config(&self) -> DbscanConfig {
        self.config
    }

    pub fn len(&self) -> usize {
        self.embeddings.len()
    }

    pub fn is_empty(&self) -> bool {
        self.embeddings.is_empty()
    }

    pub fn labels(&self) -> &[Option<ClusterId>] {
        &self.labels
    }

    /// Число созданных кластеров (включая пустые после слияний).
    pub fn cluster_count(&self) -> usize {
        self.next_cluster
    }

    /// Количество непустых кластеров.
    pub fn active_cluster_count(&self) -> usize {
        let mut ids: Vec<ClusterId> = self.labels.iter().filter_map(|l| *l).collect();
        ids.sort_unstable();
        ids.dedup();
        ids.len()
    }

    pub fn noise_indices(&self) -> Vec<usize> {
        self.labels
            .iter()
            .enumerate()
            .filter_map(|(i, l)| if l.is_none() { Some(i) } else { None })
            .collect()
    }

    pub fn cluster_members(&self, cluster: ClusterId) -> Vec<usize> {
        self.labels
            .iter()
            .enumerate()
            .filter_map(|(i, l)| if *l == Some(cluster) { Some(i) } else { None })
            .collect()
    }

    fn similarity(&self, i: usize, j: usize) -> f32 {
        let a = &self.embeddings[i];
        let b = &self.embeddings[j];
        let mut dot = 0.0f64;
        for (x, y) in a.iter().zip(b.iter()) {
            dot += f64::from(*x) * f64::from(*y);
        }
        dot as f32
    }

    /// Все соседи точки `idx`, включая её саму (similarity = 1.0).
    fn neighbors(&self, idx: usize) -> Vec<usize> {
        let mut out = Vec::new();
        for other in 0..self.embeddings.len() {
            if other == idx
                || self.similarity(idx, other) + THRESHOLD_EPS >= self.config.min_cosine_similarity
            {
                out.push(other);
            }
        }
        out
    }

    /// Добавить эмбеддинг и обновить кластеризацию.
    pub fn add_point(&mut self, embedding: &[f32]) -> Result<AddResult, VisionError> {
        let normalized = l2_normalize(embedding)?;
        match self.dim {
            Some(dim) if dim != normalized.len() => {
                return Err(VisionError::DimMismatch(dim, normalized.len()));
            }
            None => self.dim = Some(normalized.len()),
            _ => {}
        }
        let p = self.embeddings.len();
        self.embeddings.push(normalized);
        self.labels.push(None);

        let seed_neighbors = self.neighbors(p);
        if seed_neighbors.len() < self.config.min_samples {
            return Ok(AddResult {
                point_index: p,
                cluster: None,
                created_cluster: false,
                promoted_noise: Vec::new(),
                merged_clusters: Vec::new(),
            });
        }

        // Существующие кластеры среди соседей.
        let touched: Vec<ClusterId> = {
            let mut ids: Vec<ClusterId> = seed_neighbors
                .iter()
                .filter_map(|i| self.labels[*i])
                .collect();
            ids.sort_unstable();
            ids.dedup();
            ids
        };

        let (target, created_cluster) = if let Some(&first) = touched.first() {
            (first, false)
        } else {
            let id = self.next_cluster;
            self.next_cluster += 1;
            (id, true)
        };

        // Сливаем все затронутые кластеры в target (минимальный id).
        let mut merged_clusters: Vec<ClusterId> = Vec::new();
        for other in touched {
            if other != target {
                for label in self.labels.iter_mut() {
                    if *label == Some(other) {
                        *label = Some(target);
                    }
                }
                merged_clusters.push(other);
            }
        }
        merged_clusters.sort_unstable();

        let mut promoted_noise: Vec<usize> = Vec::new();
        let mut queue: Vec<usize> = Vec::new();
        let mut queued: HashSet<usize> = HashSet::new();

        // Назначаем саму точку.
        self.labels[p] = Some(target);

        // Назначаем соседей; шум продвигаем, представителей чужих кластеров
        // ставим в очередь для дальнейшего расширения.
        for &n in &seed_neighbors {
            if self.labels[n].is_none() && n != p {
                self.labels[n] = Some(target);
                promoted_noise.push(n);
                if queued.insert(n) {
                    queue.push(n);
                }
            } else if queued.insert(n) && n != p {
                queue.push(n);
            }
        }
        if queued.insert(p) {
            queue.push(p);
        }

        // BFS-расширение кластера: от каждой core-точки добавляем её соседей.
        while let Some(current) = queue.pop() {
            let current_neighbors = self.neighbors(current);
            if current_neighbors.len() < self.config.min_samples {
                continue;
            }
            for n in current_neighbors {
                match self.labels[n] {
                    None => {
                        self.labels[n] = Some(target);
                        if n != p {
                            promoted_noise.push(n);
                        }
                        if queued.insert(n) {
                            queue.push(n);
                        }
                    }
                    Some(label) if label != target => {
                        // Слияние кластера, встретившегося при расширении.
                        for l in self.labels.iter_mut() {
                            if *l == Some(label) {
                                *l = Some(target);
                            }
                        }
                        if !merged_clusters.contains(&label) {
                            merged_clusters.push(label);
                        }
                        for (member, label) in self.labels.iter().enumerate() {
                            if *label == Some(target) && queued.insert(member) {
                                queue.push(member);
                            }
                        }
                    }
                    _ => {}
                }
            }
        }

        promoted_noise.sort_unstable();
        promoted_noise.dedup();
        // Точка p не считается «продвинутой из шума».
        promoted_noise.retain(|i| *i != p);
        merged_clusters.sort_unstable();
        merged_clusters.dedup();

        Ok(AddResult {
            point_index: p,
            cluster: Some(target),
            created_cluster,
            promoted_noise,
            merged_clusters,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// Вектор, близкий к `base` (добавляем небольшой шум).
    fn jitter(base: &[f32], amount: f32, seed: u32) -> Vec<f32> {
        let mut state = seed.wrapping_mul(2654435761).wrapping_add(7);
        base.iter()
            .map(|v| {
                state = state.wrapping_mul(1103515245).wrapping_add(12345);
                let noise = ((state >> 16) % 1000) as f32 / 1000.0 - 0.5;
                v + noise * amount
            })
            .collect()
    }

    fn base(axis: usize, dim: usize) -> Vec<f32> {
        let mut v = vec![0.0f32; dim];
        v[axis] = 1.0;
        v
    }

    #[test]
    fn config_validation_and_defaults() {
        let cfg = DbscanConfig::default();
        assert_eq!(cfg.min_cosine_similarity, 0.62);
        assert_eq!(cfg.min_samples, 3);
        assert!(cfg.validate().is_ok());
        assert!(IncrementalDbscan::new(DbscanConfig {
            min_cosine_similarity: 1.5,
            min_samples: 3
        })
        .is_err());
        assert!(IncrementalDbscan::new(DbscanConfig {
            min_cosine_similarity: f32::NAN,
            min_samples: 3
        })
        .is_err());
        assert!(IncrementalDbscan::new(DbscanConfig {
            min_cosine_similarity: 0.5,
            min_samples: 0
        })
        .is_err());
        let db = IncrementalDbscan::new(cfg).unwrap();
        assert!(db.is_empty());
        assert_eq!(db.config().min_samples, 3);
    }

    #[test]
    fn first_two_similar_points_are_noise_third_forms_cluster() {
        let mut db = IncrementalDbscan::new(DbscanConfig::default()).unwrap();
        let a = base(0, 8);
        let r1 = db.add_point(&jitter(&a, 0.02, 1)).unwrap();
        assert_eq!(r1.cluster, None);
        assert!(!r1.created_cluster);
        let r2 = db.add_point(&jitter(&a, 0.02, 2)).unwrap();
        assert_eq!(r2.cluster, None);
        // Третья похожая точка — core (3 соседа включая себя) → новый кластер,
        // шумовые соседи продвигаются.
        let r3 = db.add_point(&jitter(&a, 0.02, 3)).unwrap();
        assert_eq!(r3.point_index, 2);
        assert_eq!(r3.cluster, Some(0));
        assert!(r3.created_cluster);
        assert_eq!(r3.promoted_noise, vec![0, 1]);
        assert_eq!(db.cluster_members(0), vec![0, 1, 2]);
        assert!(db.noise_indices().is_empty());
        assert_eq!(db.active_cluster_count(), 1);

        // Четвёртая похожая присоединяется к существующему кластеру.
        let r4 = db.add_point(&jitter(&a, 0.02, 4)).unwrap();
        assert_eq!(r4.cluster, Some(0));
        assert!(!r4.created_cluster);
        assert!(r4.promoted_noise.is_empty());
        assert_eq!(db.cluster_members(0), vec![0, 1, 2, 3]);
    }

    #[test]
    fn outliers_stay_noise_and_form_their_own_cluster() {
        let mut db = IncrementalDbscan::new(DbscanConfig::default()).unwrap();
        let a = base(0, 8);
        let b = base(1, 8);
        for i in 0..3 {
            db.add_point(&jitter(&a, 0.02, 10 + i)).unwrap();
        }
        // Ортогональные точки — шум (близость ~0 < 0.62).
        let r = db.add_point(&jitter(&b, 0.02, 20)).unwrap();
        assert_eq!(r.cluster, None);
        db.add_point(&jitter(&b, 0.02, 21)).unwrap();
        let r = db.add_point(&jitter(&b, 0.02, 22)).unwrap();
        assert_eq!(r.cluster, Some(1));
        assert!(r.created_cluster);
        assert_eq!(r.promoted_noise, vec![3, 4]);
        assert_eq!(db.cluster_members(1), vec![3, 4, 5]);
        assert_eq!(db.active_cluster_count(), 2);

        // Ещё один далёкий одиночка остаётся шумом.
        let far = base(7, 8);
        let r = db.add_point(&far).unwrap();
        assert_eq!(r.cluster, None);
        assert_eq!(db.noise_indices(), vec![6]);
    }

    #[test]
    fn bridging_point_merges_two_clusters() {
        // 2D-эмбеддинги: два кластера по разные стороны, мост между ними.
        let mut db = IncrementalDbscan::new(DbscanConfig {
            min_cosine_similarity: 0.62,
            min_samples: 3,
        })
        .unwrap();
        let left = |deg: f32| -> Vec<f32> {
            let r = deg.to_radians();
            vec![r.cos(), r.sin()]
        };
        // Кластер A около 0°, кластер B около 50° (cos 50° ≈ 0.643 > 0.62).
        // Чтобы A и B не были соседями напрямую, но мост был соседом обоих:
        // A: -20°, -18°, -16° (cos между A и B ~ cos 60° = 0.5 < 0.62).
        // B: 40°, 42°, 44°. Мост: 12° → cos(12-(-20))=cos32≈0.848,
        // cos(44-12)=cos32≈0.848.
        for (i, d) in [-20.0f32, -18.0, -16.0].iter().enumerate() {
            let r = db.add_point(&left(*d)).unwrap();
            if i == 2 {
                assert_eq!(r.cluster, Some(0));
            }
        }
        for (i, d) in [40.0f32, 42.0, 44.0].iter().enumerate() {
            let r = db.add_point(&left(*d)).unwrap();
            if i == 2 {
                assert_eq!(r.cluster, Some(1));
                assert!(r.created_cluster);
            }
        }
        assert_eq!(db.active_cluster_count(), 2);
        // Проверка, что кластеры действительно не связаны напрямую:
        assert!(db.similarity(2, 3) < 0.62);
        // Мост 12° → слияние кластеров 1 → 0.
        let r = db.add_point(&left(12.0)).unwrap();
        assert_eq!(r.cluster, Some(0));
        assert!(!r.created_cluster);
        assert_eq!(r.merged_clusters, vec![1]);
        assert_eq!(db.cluster_members(0), vec![0, 1, 2, 3, 4, 5, 6]);
        assert!(db.cluster_members(1).is_empty());
        assert_eq!(db.active_cluster_count(), 1);
    }

    #[test]
    fn threshold_boundary_at_0_6_with_tolerance() {
        let cfg = DbscanConfig {
            min_cosine_similarity: 0.6,
            min_samples: 2,
        };
        let mut db = IncrementalDbscan::new(cfg).unwrap();
        let a = vec![1.0f32, 0.0];
        let exact = vec![0.6f32, 0.8]; // cos = 0.6 точно
        let below = vec![-1.0f32, 0.0]; // далёкий вектор: cos < 0
        assert_eq!(db.add_point(&a).unwrap().cluster, None);
        // Ровно на границе (с допуском) — сосед, min_samples=2 → кластер.
        let r = db.add_point(&exact).unwrap();
        assert_eq!(r.cluster, Some(0));
        assert!(r.created_cluster);
        // Ниже порога — шум.
        let r = db.add_point(&below).unwrap();
        assert_eq!(r.cluster, None);
        let _ = cfg;
    }

    #[test]
    fn validation_dimensions_and_errors() {
        let mut db = IncrementalDbscan::new(DbscanConfig::default()).unwrap();
        assert!(db.add_point(&[]).is_err());
        assert!(db.add_point(&[0.0, 0.0]).is_err());
        assert!(db.add_point(&[f32::NAN, 1.0]).is_err());
        db.add_point(&[1.0, 0.0, 0.0]).unwrap();
        assert!(matches!(
            db.add_point(&[1.0, 0.0]),
            Err(VisionError::DimMismatch(3, 2))
        ));
        assert_eq!(db.len(), 1);
    }

    #[test]
    fn adding_many_points_is_deterministic() {
        let run = || {
            let mut db = IncrementalDbscan::new(DbscanConfig::default()).unwrap();
            let mut results = Vec::new();
            for i in 0..12 {
                let axis = i % 3;
                let v = jitter(&base(axis, 6), 0.01, i as u32 + 100);
                results.push(db.add_point(&v).unwrap());
            }
            (results, db.labels().to_vec(), db.active_cluster_count())
        };
        let (r1, l1, c1) = run();
        let (r2, l2, c2) = run();
        assert_eq!(r1, r2);
        assert_eq!(l1, l2);
        assert_eq!(c1, 3);
        assert_eq!(c2, 3);
    }
}
