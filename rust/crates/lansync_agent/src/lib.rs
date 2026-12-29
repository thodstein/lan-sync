//! Безопасность голосового/экранного AI-помощника LAN Sync v2.0 (этап 7):
//! Kill-Switch, классификатор опасных действий, Set-of-Mark сетка и
//! координаты (мультимониторы/DPI), Privacy Gate экрана, голосовой PTT
//! state machine с таймаутами.
//!
//! Захват экрана (`xcap`), UIA/ввод (`uiautomation-rs`, `enigo`), STT/TTS и
//! wake word — платформенные адаптеры следующего слоя.

#![forbid(unsafe_code)]

pub mod actions;
pub mod killswitch;
pub mod privacy;
pub mod ptt;
pub mod set_of_mark;

pub use actions::{
    classify_action, classify_command, ActionCategory, ActionDescriptor, ConfirmationRequirement,
    RiskAssessment, DANGEROUS_CONFIRMATION,
};
pub use killswitch::{Key, KeyEvent, KillReason, KillSwitchConfig, KillSwitchDetector, Modifiers};
pub use privacy::{ScreenPrivacyDecision, ScreenPrivacyGate, WindowInfo};
pub use ptt::{
    PttConfig, PttEffect, PttEvent, PttState, VoicePtt, MAX_LISTEN_MS, MIN_HOLD_MS,
    PROCESSING_TIMEOUT_MS, SPEAKING_TIMEOUT_MS,
};
pub use set_of_mark::{
    build_set_of_mark, cell_for_point, grid_cell_from_normalized, mark_at, mark_center_on_screen,
    normalized_to_screen, point_on_monitor, MarkCell, Monitor, Rect, ScreenPoint, SetOfMarkGrid,
    MAX_GRID_DIM, NORMALIZED_MAX,
};

/// Ошибки модуля агента.
#[derive(Debug, Clone, thiserror::Error, PartialEq)]
pub enum AgentError {
    #[error("некорректный параметр: {0}")]
    InvalidParam(String),
    #[error("недопустимый переход PTT: {0}")]
    InvalidTransition(String),
    #[error("некорректные координаты: {0}")]
    InvalidCoordinates(String),
}
