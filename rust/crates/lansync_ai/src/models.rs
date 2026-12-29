//! Выбор локальной модели по VRAM/RAM с проверкой бюджета (без OOM).

use crate::AiError;

/// Запас VRAM на системные нужды (ГБ); входит в `required_vram_gb` модели.
pub const SAFETY_MARGIN_GB: f32 = 0.25;

/// Описание локальной модели (каталог).
#[derive(Debug, Clone, PartialEq)]
pub struct LocalModelSpec {
    pub id: &'static str,
    pub name: &'static str,
    pub params_b: f32,
    /// Размер файла весов (ГБ).
    pub file_size_gb: f32,
    /// Требуемая VRAM целиком (веса + KV-кэш + буферы + vision projector).
    pub required_vram_gb: f32,
    /// Требуемая RAM для CPU/hybrid режима.
    pub required_ram_gb: f32,
    pub supports_vision: bool,
    pub quantization: &'static str,
    /// Ранг качества (больше = лучше).
    pub quality_rank: u8,
}

/// План загрузки модели.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum LoadPlan {
    /// Полностью помещается в VRAM; `headroom_gb` — свободный остаток.
    GpuOnly { headroom_gb: f32 },
    /// Часть слоёв на GPU, остальное в RAM.
    Hybrid {
        gpu_layers_fraction: f32,
        ram_needed_gb: f32,
    },
    /// Полностью на CPU (веса в RAM).
    CpuOnly { ram_needed_gb: f32 },
    /// Недостаточно ресурсов.
    Insufficient,
}

impl LoadPlan {
    pub fn is_usable(&self) -> bool {
        !matches!(self, Self::Insufficient)
    }

    fn tier_score(&self) -> u32 {
        match self {
            Self::GpuOnly { .. } => 2,
            Self::Hybrid { .. } => 1,
            Self::CpuOnly { .. } => 0,
            Self::Insufficient => 0,
        }
    }
}

impl LocalModelSpec {
    /// Проверить бюджет и выбрать режим загрузки.
    ///
    /// `GpuOnly`, если `required_vram_gb <= available_vram_gb` (требование уже
    /// включает `SAFETY_MARGIN_GB` и оверхеды, поэтому OOM не возникает).
    /// Иначе `Hybrid`, если есть хоть немного VRAM и RAM покрывает
    /// `required_ram_gb`; иначе `CpuOnly` при достаточной RAM.
    pub fn plan_load(&self, available_vram_gb: f32, available_ram_gb: f32) -> LoadPlan {
        if available_vram_gb >= self.required_vram_gb {
            return LoadPlan::GpuOnly {
                headroom_gb: available_vram_gb - self.required_vram_gb,
            };
        }
        if available_ram_gb >= self.required_ram_gb {
            if available_vram_gb > 0.0 && self.required_vram_gb > 0.0 {
                let fraction = (available_vram_gb / self.required_vram_gb).clamp(0.05, 0.95);
                return LoadPlan::Hybrid {
                    gpu_layers_fraction: fraction,
                    ram_needed_gb: self.required_ram_gb,
                };
            }
            return LoadPlan::CpuOnly {
                ram_needed_gb: self.required_ram_gb,
            };
        }
        LoadPlan::Insufficient
    }
}

/// Результат выбора модели.
#[derive(Debug, Clone, PartialEq)]
pub struct ModelSelection {
    pub spec: LocalModelSpec,
    pub plan: LoadPlan,
}

/// Каталог локальных моделей v2.0 (целевые Windows 6 ГБ VRAM + 32 ГБ RAM,
/// Android).
///
/// Qwen2.5-VL-7B Q4_K_M: файл ~4.68 ГБ, полный бюджет VRAM 5.6 ГБ (веса +
/// KV-кэш + vision projector + буферы + запас 0.25 ГБ) — помещается в 6 ГБ
/// VRAM с остатком 0.4 ГБ.
pub fn default_catalog() -> Vec<LocalModelSpec> {
    vec![
        LocalModelSpec {
            id: "qwen2.5-vl-7b-q4km",
            name: "Qwen2.5-VL-7B-Instruct Q4_K_M",
            params_b: 7.0,
            file_size_gb: 4.68,
            required_vram_gb: 5.6,
            required_ram_gb: 6.2,
            supports_vision: true,
            quantization: "Q4_K_M",
            quality_rank: 90,
        },
        LocalModelSpec {
            id: "qwen3-vl-4b-q4km",
            name: "Qwen3-VL-4B Q4_K_M",
            params_b: 4.0,
            file_size_gb: 2.5,
            required_vram_gb: 3.4,
            required_ram_gb: 3.8,
            supports_vision: true,
            quantization: "Q4_K_M",
            quality_rank: 80,
        },
        LocalModelSpec {
            id: "gemma-3-12b-q4km",
            name: "Gemma-3-12B Q4_K_M",
            params_b: 12.0,
            file_size_gb: 7.3,
            required_vram_gb: 8.8,
            required_ram_gb: 9.0,
            supports_vision: true,
            quantization: "Q4_K_M",
            quality_rank: 95,
        },
        LocalModelSpec {
            id: "qwen3-8b-q4km",
            name: "Qwen3-8B Q4_K_M",
            params_b: 8.0,
            file_size_gb: 4.9,
            required_vram_gb: 5.9,
            required_ram_gb: 6.3,
            supports_vision: false,
            quantization: "Q4_K_M",
            quality_rank: 85,
        },
        LocalModelSpec {
            id: "qwen2.5-7b-q4km",
            name: "Qwen2.5-7B-Instruct Q4_K_M",
            params_b: 7.0,
            file_size_gb: 4.4,
            required_vram_gb: 5.2,
            required_ram_gb: 5.6,
            supports_vision: false,
            quantization: "Q4_K_M",
            quality_rank: 72,
        },
        LocalModelSpec {
            id: "gemma-3-4b-q4km",
            name: "Gemma-3-4B Q4_K_M",
            params_b: 4.0,
            file_size_gb: 2.6,
            required_vram_gb: 3.0,
            required_ram_gb: 3.4,
            supports_vision: true,
            quantization: "Q4_K_M",
            quality_rank: 60,
        },
        LocalModelSpec {
            id: "qwen3-1.7b-q4km",
            name: "Qwen3-1.7B Q4_K_M (Android/CPU)",
            params_b: 1.7,
            file_size_gb: 1.1,
            required_vram_gb: 1.4,
            required_ram_gb: 1.7,
            supports_vision: false,
            quantization: "Q4_K_M",
            quality_rank: 50,
        },
    ]
}

/// Выбрать лучшую локальную модель, помещающуюся в бюджет.
///
/// Приоритет: `GpuOnly` > `Hybrid` > `CpuOnly`; внутри уровня — больший
/// `quality_rank` (при равенстве — лексикографически меньший `id`).
pub fn select_local_model(
    available_vram_gb: f32,
    available_ram_gb: f32,
    need_vision: bool,
    catalog: &[LocalModelSpec],
) -> Result<ModelSelection, AiError> {
    if !available_vram_gb.is_finite()
        || !available_ram_gb.is_finite()
        || available_vram_gb < 0.0
        || available_ram_gb < 0.0
    {
        return Err(AiError::InvalidInput(
            "VRAM/RAM должны быть конечными неотрицательными числами".into(),
        ));
    }
    let best = catalog
        .iter()
        .filter(|spec| !need_vision || spec.supports_vision)
        .filter_map(|spec| {
            let plan = spec.plan_load(available_vram_gb, available_ram_gb);
            if plan.is_usable() {
                Some((spec, plan))
            } else {
                None
            }
        })
        .max_by(|(sa, pa), (sb, pb)| {
            (pa.tier_score(), sa.quality_rank)
                .cmp(&(pb.tier_score(), sb.quality_rank))
                // При равенстве предпочитаем меньший id (max_by ищет «больший»,
                // поэтому инвертируем сравнение id).
                .then_with(|| sb.id.cmp(sa.id))
        });
    match best {
        Some((spec, plan)) => Ok(ModelSelection {
            spec: spec.clone(),
            plan,
        }),
        None => Err(AiError::NoFittingModel {
            need_vision,
            vram_gb: available_vram_gb,
            ram_gb: available_ram_gb,
        }),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn qwen_vl_7b_fits_6gb_vram_without_oom() {
        let catalog = default_catalog();
        let spec = catalog
            .iter()
            .find(|s| s.id == "qwen2.5-vl-7b-q4km")
            .expect("qwen2.5-vl-7b в каталоге");
        assert_eq!(spec.quantization, "Q4_K_M");
        assert!(spec.file_size_gb < spec.required_vram_gb);
        assert!(spec.required_vram_gb <= 6.0, "бюджет 6 ГБ VRAM");
        let plan = spec.plan_load(6.0, 32.0);
        match plan {
            LoadPlan::GpuOnly { headroom_gb } => {
                assert!((headroom_gb - 0.4).abs() < 1e-5, "headroom={headroom_gb}")
            }
            other => panic!("ожидался GpuOnly, получено {other:?}"),
        }
        assert!(plan.is_usable());

        let selection = select_local_model(6.0, 32.0, true, &catalog).unwrap();
        assert_eq!(selection.spec.id, "qwen2.5-vl-7b-q4km");
        assert!(matches!(selection.plan, LoadPlan::GpuOnly { .. }));
    }

    #[test]
    fn selection_prefers_gpu_only_then_quality() {
        let catalog = default_catalog();
        // 4 ГБ VRAM + 16 ГБ RAM, нужно зрение → Qwen3-VL-4B полностью на GPU.
        let sel = select_local_model(4.0, 16.0, true, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen3-vl-4b-q4km");
        assert!(matches!(sel.plan, LoadPlan::GpuOnly { .. }));

        // 8 ГБ VRAM, зрение → Qwen2.5-VL-7B на GPU (Gemma-3-12B не влезает
        // целиком: 8.8 > 8, остаётся только hybrid).
        let sel = select_local_model(8.0, 32.0, true, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen2.5-vl-7b-q4km");
        // 5 ГБ VRAM: Qwen2.5-VL-7B только hybrid, поэтому GPU-only
        // Qwen3-VL-4B (rank 80) выигрывает.
        let sel = select_local_model(5.0, 32.0, true, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen3-vl-4b-q4km");
        // 9 ГБ VRAM → Gemma-3-12B (rank 95) полностью на GPU.
        let sel = select_local_model(9.0, 32.0, true, &catalog).unwrap();
        assert_eq!(sel.spec.id, "gemma-3-12b-q4km");
        assert!(matches!(sel.plan, LoadPlan::GpuOnly { .. }));

        // Без требования зрения на 6 ГБ VRAM лучший помещающийся GPU-вариант —
        // Qwen2.5-VL-7B (rank 90), он же умеет и текст.
        let sel = select_local_model(6.0, 32.0, false, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen2.5-vl-7b-q4km");
        // 7 ГБ VRAM + 32 ГБ RAM: Gemma-3-12B всё ещё не влезает (8.8),
        // Qwen2.5-VL-7B GpuOnly; текстовые модели ниже по рангу.
        let sel = select_local_model(7.0, 32.0, false, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen2.5-vl-7b-q4km");
        // Без зрения 2 ГБ VRAM + 8 ГБ RAM: Qwen3-8B/7B → Hybrid,
        // Qwen3-1.7B → GpuOnly (1.4 ≤ 2) — предпочитаем GPU-only.
        let sel = select_local_model(2.0, 8.0, false, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen3-1.7b-q4km");
        assert!(matches!(sel.plan, LoadPlan::GpuOnly { .. }));
    }

    #[test]
    fn hybrid_and_cpu_only_plans() {
        let catalog = default_catalog();
        let qwen_vl = catalog
            .iter()
            .find(|s| s.id == "qwen2.5-vl-7b-q4km")
            .unwrap();
        // 2 ГБ VRAM + 8 ГБ RAM → hybrid.
        match qwen_vl.plan_load(2.0, 8.0) {
            LoadPlan::Hybrid {
                gpu_layers_fraction,
                ram_needed_gb,
            } => {
                assert!((gpu_layers_fraction - 2.0 / 5.6).abs() < 1e-5);
                assert_eq!(ram_needed_gb, 6.2);
            }
            other => panic!("ожидался Hybrid, получено {other:?}"),
        }
        // 0 ГБ VRAM + 32 ГБ RAM → CPU-only.
        assert_eq!(
            qwen_vl.plan_load(0.0, 32.0),
            LoadPlan::CpuOnly { ram_needed_gb: 6.2 }
        );
        // 1 ГБ VRAM + 1 ГБ RAM → недостаточно.
        assert_eq!(qwen_vl.plan_load(1.0, 1.0), LoadPlan::Insufficient);
        assert!(!LoadPlan::Insufficient.is_usable());
        // Ровно на границе VRAM → GpuOnly с нулевым остатком.
        assert_eq!(
            qwen_vl.plan_load(5.6, 0.0),
            LoadPlan::GpuOnly { headroom_gb: 0.0 }
        );
    }

    #[test]
    fn no_fitting_model_and_invalid_inputs() {
        let catalog = default_catalog();
        let err = select_local_model(0.5, 1.0, true, &catalog).unwrap_err();
        assert!(matches!(
            err,
            AiError::NoFittingModel {
                need_vision: true,
                ..
            }
        ));
        let err = select_local_model(4.0, 16.0, true, &[]).unwrap_err();
        assert!(matches!(err, AiError::NoFittingModel { .. }));
        assert!(select_local_model(-1.0, 16.0, false, &catalog).is_err());
        assert!(select_local_model(f32::NAN, 16.0, false, &catalog).is_err());
        assert!(select_local_model(1.0, f32::INFINITY, false, &catalog).is_err());
        // Android-профиль: 1.5 ГБ VRAM, 4 ГБ RAM, без зрения → 1.7B.
        let sel = select_local_model(1.5, 4.0, false, &catalog).unwrap();
        assert_eq!(sel.spec.id, "qwen3-1.7b-q4km");
        // 0 VRAM + 32 RAM, зрение → CPU-only одна из vision-моделей.
        let sel = select_local_model(0.0, 32.0, true, &catalog).unwrap();
        assert!(sel.spec.supports_vision);
        assert!(matches!(sel.plan, LoadPlan::CpuOnly { .. }));
    }
}
