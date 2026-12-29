//! Автономное управление питанием ПК (LAN Sync v2.0, этап 3): чистые модели
//! расписаний, политик, защит активности/батареи и энергопрофилей.
//!
//! Адаптеры Win32 (`PowrProf.dll`, `SetThreadExecutionState`,
//! `GetLastInputInfo`, служба Session 0) подключаются отдельным слоем; этот
//! крейт содержит проверяемую логику принятия решений без платформенных
//! вызовов.

#![forbid(unsafe_code)]

pub mod activity;
pub mod battery;
pub mod cron;
pub mod policy;
pub mod profile;
pub mod schedule;
pub mod time;

pub use battery::{BatteryAction, BatteryGuard, BATTERY_FORCE_HIBERNATE_BELOW};
pub use cron::{CronSchedule, CRON_DOW_ANY_MASK};
pub use policy::{
    PowerPolicy, PowerSession, SessionDecision, SmartSyncController, TargetPowerState,
    SMART_SYNC_EMPTY_GRACE_MINUTES,
};
pub use profile::{EnergyProfile, EnergyProfileConfig};
pub use schedule::{
    PowerSchedule, ScheduleKind, MAX_ACTIVE_DURATION_MINUTES, MAX_INTERVAL_MINUTES,
    MIN_ACTIVE_DURATION_MINUTES, MIN_INTERVAL_MINUTES,
};
pub use time::CivilTime;
// Дополнительные guard-типы живут в подмодуле `policy` и реэкспортируются ниже.
pub use policy::{
    ActivityDecision, ActivityInputOutcome, InputOutcome, UserActivityGuard, CONFIRM_WINDOW_SECS,
    EXTEND_MINUTES, EXTEND_SECS, RECENT_INPUT_CANCEL_WINDOW_SECS,
};

/// Ошибки модуля питания.
#[derive(Debug, Clone, thiserror::Error, PartialEq, Eq)]
pub enum PowerError {
    #[error("некорректное поле cron «{field}»: {reason}")]
    InvalidCronField { field: &'static str, reason: String },
    #[error("некорректное cron-выражение: {0}")]
    InvalidCron(String),
    #[error("некорректное расписание: {0}")]
    InvalidSchedule(String),
    #[error("длительность активности {0} мин вне диапазона 5..=960")]
    InvalidDuration(u16),
    #[error("интервал {0} мин вне диапазона 1..=10080")]
    InvalidInterval(u32),
    #[error("некорректные дата/время: {0}")]
    InvalidCivilTime(String),
    #[error("некорректный процент батареи: {0}")]
    InvalidBatteryPercent(u8),
    #[error("некорректный порог батареи: {0}")]
    InvalidBatteryThreshold(u8),
    #[error("некорректное состояние: {0}")]
    InvalidState(&'static str),
}
