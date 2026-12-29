//! Гибридный AI-оркестратор и Privacy Gate LAN Sync v2.0 (этап 6).
//!
//! * `privacy`: Privacy Gate (`STRICT_LOCAL`/`SANITIZED_CLOUD`/`FULL_CLOUD`),
//!   белый список директорий, детерминированное маскирование PII, проверка и
//!   удаление EXIF/GPS/XMP метаданных;
//! * `router`: конфиг 15 типов провайдеров, fallback chain по приоритету при
//!   429/5xx/сетевых ошибках, rate limit, health/latency/tokens/errors;
//! * `sse`: потоковый SSE-парсер (`data:`, `[DONE]`, частичные/многобайтовые
//!   чанки) и извлечение дельт OpenAI/Gemini;
//! * `models`: выбор локальной модели по VRAM/RAM (Qwen2.5-VL-7B Q4_K_M на
//!   6 ГБ VRAM с проверкой бюджета без OOM).
//!
//! Реальные HTTP/MTProto-вызовы и загрузка весов — адаптеры следующего слоя.

#![forbid(unsafe_code)]

pub mod models;
pub mod privacy;
pub mod router;
pub mod sse;

pub use models::{
    default_catalog, select_local_model, LoadPlan, LocalModelSpec, ModelSelection, SAFETY_MARGIN_GB,
};
pub use privacy::{
    contains_sensitive_metadata, find_metadata_markers, luhn_valid, mask_pii, mask_pii_with_count,
    sanitize_image_plan, snils_valid, strip_metadata, valid_inn, Destination, MetadataMarker,
    PrivacyDecision, PrivacyGate, PrivacyLevel, PII_MASK,
};
pub use router::{
    AiRequest, AiResponse, AiRouter, HealthState, ProviderConfig, ProviderHealth, ProviderKind,
    ProviderProtocol, RateWindow, RawResponse, RouterError,
};
pub use sse::{extract_text_delta, SseEvent, SseParser};

/// Ошибки Privacy Gate, метаданных, SSE и выбора модели.
#[derive(Debug, Clone, thiserror::Error, PartialEq)]
pub enum AiError {
    #[error("Privacy Gate заблокировал отправку: уровень {level:?}, назначение {destination:?}")]
    PrivacyBlocked {
        level: PrivacyLevel,
        destination: Destination,
    },
    #[error("ошибка метаданных изображения: {0}")]
    Metadata(String),
    #[error("неподдерживаемый формат изображения для очистки метаданных")]
    UnsupportedImage,
    #[error("некорректный ввод: {0}")]
    InvalidInput(String),
    #[error("ошибка SSE/JSON: {0}")]
    Sse(String),
    #[error("нет подходящей локальной модели (vision={need_vision}, VRAM={vram_gb} ГБ, RAM={ram_gb} ГБ)")]
    NoFittingModel {
        need_vision: bool,
        vram_gb: f32,
        ram_gb: f32,
    },
}
