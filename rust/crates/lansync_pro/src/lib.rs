//! Экосистема ПРО LAN Sync v2.0 (этап 8): 7 модулей.
//!
//! * `screen_recall` — кольцевой буфер 7–14 дней, dedupe по хэшу кадра,
//!   чёрный список окон, Panic Lock;
//! * `scribe` — Meeting Scribe: 2 канала (Я/Собеседники), структурированный
//!   протокол (тезисы/задачи/сроки), экспорт Markdown/JSON/DocRadar;
//! * `kvm` — Zero-Lag KVM: бюджет задержки <150 мс, Privacy Curtain, энкодер;
//! * `clipboard` — Continuity Clipboard: фильтр паролей/карт/кодов, затирание
//!   через 30 с, шифрованная история последних 200, типы;
//! * `rpa` — Visual RPA: JSON-шаги с ID элементов, валидация, воспроизведение
//!   за 2 с, 0 токенов LLM;
//! * `trip_guard` — Trip Guard/телеметрия/hot folders;
//! * `updater` — Self-Updater: Ed25519 манифест/ассет, SHA-256, атомарный
//!   план замены и откат, контракт `SelfReplacer`.
//!
//! Системные адаптеры (`xcap`, WASAPI, NVENC/Media Foundation, `arboard`,
//! `enigo`, `notify`, `self_replace`) — следующий слой; здесь проверяемая
//! детерминированная логика.

#![forbid(unsafe_code)]

pub mod clipboard;
pub mod kvm;
pub mod rpa;
pub mod screen_recall;
pub mod scribe;
pub mod trip_guard;
pub mod updater;

pub use clipboard::{
    classify_text, detect_sensitive, ClipboardAction, ClipboardContent, ClipboardEntry,
    ClipboardKind, ContinuityClipboard, CopyOutcome, SensitivityReason, HISTORY_LIMIT,
    SENSITIVE_WIPE_SECS,
};
pub use kvm::{
    choose_encoder, evaluate_latency, EncoderChoice, EncoderKind, KvmSession, LatencyBudget,
    LatencyMargin, KVM_LATENCY_BUDGET_MS,
};
pub use rpa::{
    parse_script, run_script, validate_script, ElementTarget, ExecutableAction, RpaElementMap,
    RpaError, RpaScript, RpaStep, RunReport, MAX_RPA_STEPS, MAX_TYPE_LEN, REPLAY_BUDGET_MS,
};
pub use screen_recall::{
    FrameMeta, PanicLockReport, RecallPushOutcome, RecallStats, ScreenRecallBuffer,
    DEFAULT_RECALL_BLACKLIST, MAX_RETENTION_DAYS, MIN_RETENTION_DAYS,
};
pub use scribe::{
    build_protocol, Channel, ChannelStats, DocRadarExport, MeetingProtocol, TaskItem,
    TranscriptSegment,
};
pub use trip_guard::{
    evaluate_telemetry, Alert, AlertKind, AlertSeverity, DispatchedAction, FsEvent, HotAction,
    HotEventKind, HotFolderRule, HotFolderWatcher, HungProcess, SecurityEvent, TelemetrySample,
    Thresholds, TripAlert, TripAlertKind, TripGuard,
};
pub use updater::{
    parse_and_verify_manifest, plan_replacement, plan_rollback, sha256_hex, sign_asset,
    sign_manifest, verify_asset, verify_manifest, AssetKind, ReplaceStep, ReplacementPlan,
    SelfReplacer, SimulatedFs, SimulatedSelfReplacer, UpdateAsset, UpdateManifest, UpdateTarget,
};

/// Ошибки модулей ПРО.
#[derive(Debug, Clone, thiserror::Error, PartialEq)]
pub enum ProError {
    #[error("некорректный параметр: {0}")]
    InvalidParam(String),
    #[error("ошибка сериализации: {0}")]
    Serialization(String),
    #[error("лимит воспроизведения превышен: нужно {needed_ms} мс, бюджет {budget_ms} мс")]
    BudgetExceeded { needed_ms: u64, budget_ms: u64 },
    #[error("ошибка шифрования/аутентификации")]
    Crypto,
    #[error("превышен бюджет задержки KVM: {total_ms} мс (строго < 150 мс)")]
    LatencyOverBudget { total_ms: f32 },
    #[error("подпись недействительна: {0}")]
    InvalidSignature(String),
    #[error("проверка ассета не пройдена: {0}")]
    AssetVerification(String),
    #[error("откат невозможен: {0}")]
    RollbackUnsupported(String),
}
