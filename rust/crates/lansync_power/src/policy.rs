//! Политики питания (`SMART_SYNC_WITH_CAP`, `FIXED_WINDOW`, `STAY_AWAKE`),
//! цели S4/S0-S3/S5, `UserActivityGuard` и `BatteryGuard` (реэкспорт из
//! `battery`).

pub use crate::battery::{BatteryAction, BatteryGuard};
pub use crate::schedule::PowerPolicy;
use crate::PowerError;

pub use crate::activity::{
    ActivityDecision, ActivityInputOutcome, InputOutcome, UserActivityGuard,
    UserActivityGuard as ActivityGuard, CONFIRM_WINDOW_SECS, EXTEND_MINUTES, EXTEND_SECS,
    RECENT_INPUT_CANCEL_WINDOW_SECS,
};

/// Grace-период пустой очереди в `SMART_SYNC_WITH_CAP`: 3 минуты.
pub const SMART_SYNC_EMPTY_GRACE_MINUTES: i64 = 3;

/// Целевое состояние питания после завершения окна.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum TargetPowerState {
    /// Гибернация S4 (по умолчанию).
    #[default]
    HibernateS4,
    /// Сон S0 Low Power Idle … S3.
    SleepS0S3,
    /// Полное выключение S5.
    ShutdownS5,
}

impl TargetPowerState {
    /// Метка ACPI для журнала/UI.
    pub fn acpi_label(self) -> &'static str {
        match self {
            Self::HibernateS4 => "S4",
            Self::SleepS0S3 => "S0-S3",
            Self::ShutdownS5 => "S5",
        }
    }

    /// Требует ли состояние полного выключения сессии (все три варианта
    /// завершают активное окно и выключают/усыпляют ПК).
    pub fn ends_session(self) -> bool {
        true
    }
}

/// Решение сессии после оценки очереди/трафика.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SessionDecision {
    /// Продолжаем работать (очередь/трафик активны или grace не истёк).
    StayAwake,
    /// Очередь пуста дольше grace — досрочный выход из окна.
    ExitEarly { target: TargetPowerState },
    /// Достигнут потолок `active_duration_minutes`.
    CapReached { target: TargetPowerState },
}

impl SessionDecision {
    pub fn is_stay_awake(&self) -> bool {
        matches!(self, Self::StayAwake)
    }
}

/// Состояние одной сессии питания, запущенной по расписанию.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PowerSession {
    policy: PowerPolicy,
    target: TargetPowerState,
    cap_minutes: i64,
    started_at_min: i64,
    empty_since_min: Option<i64>,
    finished: bool,
}

impl PowerSession {
    /// Начать сессию. Длительность проверяется (5 мин – 16 ч).
    pub fn new(
        policy: PowerPolicy,
        target: TargetPowerState,
        duration_minutes: u16,
        started_at_min: i64,
    ) -> Result<Self, PowerError> {
        crate::schedule::PowerSchedule::validate_duration(duration_minutes)?;
        Ok(Self {
            policy,
            target,
            cap_minutes: i64::from(duration_minutes),
            started_at_min,
            empty_since_min: None,
            finished: false,
        })
    }

    pub fn policy(&self) -> PowerPolicy {
        self.policy
    }

    pub fn target(&self) -> TargetPowerState {
        self.target
    }

    pub fn cap_minutes(&self) -> i64 {
        self.cap_minutes
    }

    pub fn started_at_min(&self) -> i64 {
        self.started_at_min
    }

    pub fn cap_deadline_min(&self) -> i64 {
        self.started_at_min + self.cap_minutes
    }

    pub fn is_finished(&self) -> bool {
        self.finished
    }

    /// Оценить состояние в момент `now_min`.
    ///
    /// * `queue_len` — число элементов очереди синхронизации;
    /// * `active_transfer` — идёт ли активная передача прямо сейчас.
    ///
    /// `SMART_SYNC_WITH_CAP`: активный трафик (очередь или передача) продлевает
    /// работу до потолка; при пустой очереди отсчитывается grace 3 минуты, после
    /// чего сессия завершается досрочно. `FIXED_WINDOW`: завершение ровно по
    /// потолку. `STAY_AWAKE`: никогда не завершается автоматически.
    pub fn evaluate(
        &mut self,
        now_min: i64,
        queue_len: usize,
        active_transfer: bool,
    ) -> SessionDecision {
        if self.policy == PowerPolicy::StayAwake {
            return SessionDecision::StayAwake;
        }
        let elapsed = (now_min - self.started_at_min).max(0);
        if elapsed >= self.cap_minutes {
            self.finished = true;
            return SessionDecision::CapReached {
                target: self.target,
            };
        }
        match self.policy {
            PowerPolicy::FixedWindow => SessionDecision::StayAwake,
            PowerPolicy::StayAwake => SessionDecision::StayAwake,
            PowerPolicy::SmartSyncWithCap => {
                let busy = queue_len > 0 || active_transfer;
                if busy {
                    self.empty_since_min = None;
                    SessionDecision::StayAwake
                } else {
                    let since = match self.empty_since_min {
                        Some(prev) if prev <= now_min => prev,
                        _ => {
                            self.empty_since_min = Some(now_min);
                            now_min
                        }
                    };
                    if now_min - since >= SMART_SYNC_EMPTY_GRACE_MINUTES {
                        self.finished = true;
                        SessionDecision::ExitEarly {
                            target: self.target,
                        }
                    } else {
                        SessionDecision::StayAwake
                    }
                }
            }
        }
    }
}

/// Упрощённый контроллер `SMART_SYNC_WITH_CAP` (обёртка над `PowerSession`
/// для сценариев без полного расписания).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SmartSyncController {
    session: PowerSession,
}

impl SmartSyncController {
    pub fn new(
        duration_minutes: u16,
        started_at_min: i64,
        target: TargetPowerState,
    ) -> Result<Self, PowerError> {
        Ok(Self {
            session: PowerSession::new(
                PowerPolicy::SmartSyncWithCap,
                target,
                duration_minutes,
                started_at_min,
            )?,
        })
    }

    pub fn tick(
        &mut self,
        now_min: i64,
        queue_len: usize,
        active_transfer: bool,
    ) -> SessionDecision {
        self.session.evaluate(now_min, queue_len, active_transfer)
    }

    pub fn session(&self) -> &PowerSession {
        &self.session
    }
}

/// Реэкспорт решения `BatteryGuard` для удобства пользователей модуля.
pub use crate::battery::BatteryAction as BatteryGuardAction;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn smart_sync_empty_queue_grace_3_minutes() {
        let mut s = SmartSyncController::new(30, 1_000, TargetPowerState::HibernateS4).unwrap();
        // Очередь пуста с t0: t0 и t0+2 ещё работаем, t0+3 — досрочный выход.
        assert_eq!(s.tick(1_000, 0, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(1_002, 0, false), SessionDecision::StayAwake);
        assert_eq!(
            s.tick(1_003, 0, false),
            SessionDecision::ExitEarly {
                target: TargetPowerState::HibernateS4
            }
        );
        assert!(s.session().is_finished());
    }

    #[test]
    fn smart_sync_active_traffic_extends_to_cap() {
        let mut s = SmartSyncController::new(10, 0, TargetPowerState::SleepS0S3).unwrap();
        // Очередь пуста 2 минуты, затем активный трафик сбрасывает grace.
        assert_eq!(s.tick(0, 0, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(2, 0, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(3, 1, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(4, 0, true), SessionDecision::StayAwake);
        // Трафик закончился в t=8 → grace до t=11, но потолок t=10.
        assert_eq!(s.tick(8, 0, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(9, 0, false), SessionDecision::StayAwake);
        assert_eq!(
            s.tick(10, 0, false),
            SessionDecision::CapReached {
                target: TargetPowerState::SleepS0S3
            }
        );
    }

    #[test]
    fn smart_sync_exit_early_before_cap_when_idle_after_traffic() {
        let mut s = SmartSyncController::new(30, 100, TargetPowerState::HibernateS4).unwrap();
        assert_eq!(s.tick(100, 5, true), SessionDecision::StayAwake);
        assert_eq!(s.tick(105, 0, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(107, 0, false), SessionDecision::StayAwake);
        // Новый трафик на 107.5 (в минутах — 108) сбрасывает grace.
        assert_eq!(s.tick(108, 2, false), SessionDecision::StayAwake);
        assert_eq!(s.tick(109, 0, false), SessionDecision::StayAwake);
        assert_eq!(
            s.tick(112, 0, false),
            SessionDecision::ExitEarly {
                target: TargetPowerState::HibernateS4
            }
        );
    }

    #[test]
    fn smart_sync_active_up_to_cap_even_if_queue_never_empties() {
        let mut s = SmartSyncController::new(5, 0, TargetPowerState::ShutdownS5).unwrap();
        for t in 0..5 {
            assert_eq!(s.tick(t, 10, true), SessionDecision::StayAwake);
        }
        assert_eq!(
            s.tick(5, 10, true),
            SessionDecision::CapReached {
                target: TargetPowerState::ShutdownS5
            }
        );
    }

    #[test]
    fn fixed_window_ignores_queue() {
        let mut s = PowerSession::new(
            PowerPolicy::FixedWindow,
            TargetPowerState::HibernateS4,
            60,
            0,
        )
        .unwrap();
        assert_eq!(s.evaluate(59, 100, true), SessionDecision::StayAwake);
        assert_eq!(
            s.evaluate(60, 100, true),
            SessionDecision::CapReached {
                target: TargetPowerState::HibernateS4
            }
        );
    }

    #[test]
    fn stay_awake_never_auto_ends() {
        let mut s =
            PowerSession::new(PowerPolicy::StayAwake, TargetPowerState::HibernateS4, 5, 0).unwrap();
        assert_eq!(s.evaluate(1_000_000, 0, false), SessionDecision::StayAwake);
        assert!(!s.is_finished());
        assert_eq!(s.policy(), PowerPolicy::StayAwake);
        assert_eq!(s.target(), TargetPowerState::HibernateS4);
        assert_eq!(s.cap_minutes(), 5);
        assert_eq!(s.started_at_min(), 0);
        assert_eq!(s.cap_deadline_min(), 5);
    }

    #[test]
    fn session_validation_and_clock_skew() {
        assert!(PowerSession::new(
            PowerPolicy::FixedWindow,
            TargetPowerState::HibernateS4,
            4,
            0
        )
        .is_err());
        assert!(PowerSession::new(
            PowerPolicy::FixedWindow,
            TargetPowerState::HibernateS4,
            961,
            0
        )
        .is_err());
        let mut s = PowerSession::new(
            PowerPolicy::FixedWindow,
            TargetPowerState::HibernateS4,
            10,
            100,
        )
        .unwrap();
        // Время «назад» не даёт отрицательного elapsed и не завершает сессию.
        assert_eq!(s.evaluate(50, 0, false), SessionDecision::StayAwake);
        assert_eq!(
            s.evaluate(110, 0, false),
            SessionDecision::CapReached {
                target: TargetPowerState::HibernateS4
            }
        );
    }

    #[test]
    fn target_states_labels() {
        assert_eq!(TargetPowerState::default(), TargetPowerState::HibernateS4);
        assert_eq!(TargetPowerState::HibernateS4.acpi_label(), "S4");
        assert_eq!(TargetPowerState::SleepS0S3.acpi_label(), "S0-S3");
        assert_eq!(TargetPowerState::ShutdownS5.acpi_label(), "S5");
        assert!(TargetPowerState::HibernateS4.ends_session());
        assert!(SessionDecision::StayAwake.is_stay_awake());
    }
}
