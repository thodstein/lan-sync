//! `UserActivityGuard`: защита от выключения при активности пользователя.
//!
//! Правила (секундная точность):
//! * ввод в пределах 10 минут (600 с) до планового выключения отменяет
//!   автовыключение (`CanceledAutoShutdown`);
//! * за 60 с до выключения показывается окно подтверждения «Отменить /
//!   Продлить на 30 мин»;
//! * ввод во время окна подтверждения сбрасывает 60-секундный таймер
//!   (подтверждение перезапускается, выключение сдвигается);
//! * `extend()` продлевает выключение на 30 минут от текущего момента;
//! * `cancel()` отменяет автовыключение до следующего расписания.

use crate::PowerError;

/// Ввод за последние 10 минут до выключения отменяет его.
pub const RECENT_INPUT_CANCEL_WINDOW_SECS: i64 = 600;
/// Окно подтверждения перед выключением.
pub const CONFIRM_WINDOW_SECS: i64 = 60;
/// Продление по кнопке «Продлить на 30 мин».
pub const EXTEND_MINUTES: u32 = 30;
/// То же в секундах.
pub const EXTEND_SECS: i64 = 1800;

/// Решение guard'а на момент `tick`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ActivityDecision {
    /// До окна подтверждения ещё далеко.
    Armed { shutdown_at_sec: i64 },
    /// Пора показать окно «Отменить / Продлить на 30 мин».
    Prompt {
        deadline_sec: i64,
        extend_minutes: u32,
    },
    /// Пользователь не ответил — выполняем выключение.
    PowerOff,
    /// Автовыключение отменено (вводом или явно).
    Canceled,
}

/// Результат `record_input`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum InputOutcome {
    /// Ввод учтён, выключение не затронуто.
    Recorded,
    /// Ввод в пределах 10 минут до выключения отменил автовыключение.
    CanceledAutoShutdown,
    /// Ввод в окне подтверждения сбросил 60-секундный таймер.
    ConfirmationReset { new_deadline_sec: i64 },
    /// Ввод после отмены/выключения ничего не меняет.
    Ignored,
}

/// Псевдоним для обратной совместимости имени.
pub type ActivityInputOutcome = InputOutcome;

/// Guard активности пользователя.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UserActivityGuard {
    planned_shutdown_sec: i64,
    confirm_active: bool,
    last_input_sec: Option<i64>,
    canceled: bool,
    powered_off: bool,
    prompt_resets: u32,
}

impl UserActivityGuard {
    /// Создать guard с плановым временем выключения (Unix-секунды).
    pub fn new(planned_shutdown_sec: i64) -> Self {
        Self {
            planned_shutdown_sec,
            confirm_active: false,
            last_input_sec: None,
            canceled: false,
            powered_off: false,
            prompt_resets: 0,
        }
    }

    /// Текущее плановое время выключения.
    pub fn planned_shutdown_sec(&self) -> i64 {
        self.planned_shutdown_sec
    }

    pub fn last_input_sec(&self) -> Option<i64> {
        self.last_input_sec
    }

    /// Сколько раз ввод сбрасывал окно подтверждения.
    pub fn prompt_resets(&self) -> u32 {
        self.prompt_resets
    }

    pub fn is_canceled(&self) -> bool {
        self.canceled
    }

    pub fn is_powered_off(&self) -> bool {
        self.powered_off
    }

    /// Зафиксировать ввод пользователя (мышь/клавиатура).
    pub fn record_input(&mut self, now_sec: i64) -> InputOutcome {
        self.last_input_sec = Some(now_sec);
        if self.canceled || self.powered_off {
            return InputOutcome::Ignored;
        }
        if self.confirm_active {
            // Окно подтверждения уже показано: сбрасываем 60-секундный таймер.
            let new_deadline = now_sec + CONFIRM_WINDOW_SECS;
            if new_deadline > self.planned_shutdown_sec {
                self.planned_shutdown_sec = new_deadline;
            }
            self.prompt_resets += 1;
            return InputOutcome::ConfirmationReset {
                new_deadline_sec: self.planned_shutdown_sec,
            };
        }
        // Ввод в пределах 10 минут до планового выключения отменяет его.
        if self.planned_shutdown_sec - now_sec <= RECENT_INPUT_CANCEL_WINDOW_SECS
            && now_sec <= self.planned_shutdown_sec
        {
            self.canceled = true;
            return InputOutcome::CanceledAutoShutdown;
        }
        InputOutcome::Recorded
    }

    /// Оценить состояние в момент `now_sec`.
    pub fn tick(&mut self, now_sec: i64) -> ActivityDecision {
        if self.canceled {
            return ActivityDecision::Canceled;
        }
        if self.powered_off {
            return ActivityDecision::PowerOff;
        }
        if now_sec >= self.planned_shutdown_sec {
            self.powered_off = true;
            return ActivityDecision::PowerOff;
        }
        if self.confirm_active {
            return ActivityDecision::Prompt {
                deadline_sec: self.planned_shutdown_sec,
                extend_minutes: EXTEND_MINUTES,
            };
        }
        if now_sec >= self.planned_shutdown_sec - CONFIRM_WINDOW_SECS {
            // Страховка: если ввод был в пределах 10 минут, но guard не видел
            // его через record_input (например, восстановление состояния).
            if let Some(last) = self.last_input_sec {
                let delta = self.planned_shutdown_sec - last;
                if (0..=RECENT_INPUT_CANCEL_WINDOW_SECS).contains(&delta) {
                    self.canceled = true;
                    return ActivityDecision::Canceled;
                }
            }
            self.confirm_active = true;
            return ActivityDecision::Prompt {
                deadline_sec: self.planned_shutdown_sec,
                extend_minutes: EXTEND_MINUTES,
            };
        }
        ActivityDecision::Armed {
            shutdown_at_sec: self.planned_shutdown_sec,
        }
    }

    /// Продлить выключение на 30 минут от `now_sec` (кнопка «Продлить на 30 мин»).
    pub fn extend(&mut self, now_sec: i64) -> Result<i64, PowerError> {
        if self.canceled || self.powered_off {
            return Err(PowerError::InvalidState(
                "нельзя продлить отменённое или завершённое выключение",
            ));
        }
        self.planned_shutdown_sec = now_sec + EXTEND_SECS;
        self.confirm_active = false;
        self.last_input_sec = None;
        Ok(self.planned_shutdown_sec)
    }

    /// Явно отменить автовыключение.
    pub fn cancel(&mut self) -> Result<(), PowerError> {
        if self.powered_off {
            return Err(PowerError::InvalidState("выключение уже выполнено"));
        }
        self.canceled = true;
        self.confirm_active = false;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn armed_then_prompt_at_t_minus_60() {
        let mut g = UserActivityGuard::new(10_000);
        assert_eq!(
            g.tick(9_000),
            ActivityDecision::Armed {
                shutdown_at_sec: 10_000
            }
        );
        assert_eq!(
            g.tick(9_939),
            ActivityDecision::Armed {
                shutdown_at_sec: 10_000
            }
        );
        assert_eq!(
            g.tick(9_940),
            ActivityDecision::Prompt {
                deadline_sec: 10_000,
                extend_minutes: 30
            }
        );
        assert_eq!(
            g.tick(9_999),
            ActivityDecision::Prompt {
                deadline_sec: 10_000,
                extend_minutes: 30
            }
        );
        assert_eq!(g.tick(10_000), ActivityDecision::PowerOff);
        assert!(g.is_powered_off());
        assert_eq!(g.tick(10_001), ActivityDecision::PowerOff);
    }

    #[test]
    fn input_within_10_minutes_cancels_auto_shutdown() {
        // Ввод за 10 минут ровно (600 с) — отмена.
        let mut g = UserActivityGuard::new(10_000);
        assert_eq!(g.record_input(9_400), InputOutcome::CanceledAutoShutdown);
        assert!(g.is_canceled());
        assert_eq!(g.tick(9_400), ActivityDecision::Canceled);
        assert_eq!(g.tick(10_000), ActivityDecision::Canceled);

        // Ввод за 601 с — не отмена.
        let mut g = UserActivityGuard::new(10_000);
        assert_eq!(g.record_input(9_399), InputOutcome::Recorded);
        assert!(!g.is_canceled());
        assert_eq!(
            g.tick(9_939),
            ActivityDecision::Armed {
                shutdown_at_sec: 10_000
            }
        );
    }

    #[test]
    fn input_after_shutdown_is_ignored() {
        let mut g = UserActivityGuard::new(1_000);
        assert_eq!(g.tick(1_000), ActivityDecision::PowerOff);
        assert_eq!(g.record_input(1_001), InputOutcome::Ignored);
        assert_eq!(g.record_input(1_002), InputOutcome::Ignored);
    }

    #[test]
    fn input_during_prompt_resets_60s_timer() {
        let mut g = UserActivityGuard::new(10_000);
        // Вход в окно подтверждения в 9_940.
        assert!(matches!(g.tick(9_940), ActivityDecision::Prompt { .. }));
        // Ввод в 9_970 сдвигает дедлайн до 10_030.
        assert_eq!(
            g.record_input(9_970),
            InputOutcome::ConfirmationReset {
                new_deadline_sec: 10_030
            }
        );
        assert_eq!(g.prompt_resets(), 1);
        assert_eq!(g.planned_shutdown_sec(), 10_030);
        // В момент старого дедлайна ещё ждём.
        assert_eq!(
            g.tick(10_000),
            ActivityDecision::Prompt {
                deadline_sec: 10_030,
                extend_minutes: 30
            }
        );
        // Повторный ввод в 10_010 сдвигает до 10_070.
        assert_eq!(
            g.record_input(10_010),
            InputOutcome::ConfirmationReset {
                new_deadline_sec: 10_070
            }
        );
        assert_eq!(g.prompt_resets(), 2);
        assert_eq!(
            g.tick(10_069),
            ActivityDecision::Prompt {
                deadline_sec: 10_070,
                extend_minutes: 30
            }
        );
        assert_eq!(g.tick(10_070), ActivityDecision::PowerOff);
    }

    #[test]
    fn extend_by_30_minutes_from_prompt() {
        let mut g = UserActivityGuard::new(10_000);
        assert!(matches!(g.tick(9_950), ActivityDecision::Prompt { .. }));
        let new_time = g.extend(9_960).expect("extend");
        assert_eq!(new_time, 9_960 + 1800);
        // После продления снова Armed.
        assert_eq!(
            g.tick(10_000),
            ActivityDecision::Armed {
                shutdown_at_sec: 11_760
            }
        );
        // Следующее окно подтверждения — за 60 с до нового времени.
        assert!(matches!(g.tick(11_700), ActivityDecision::Prompt { .. }));
        assert_eq!(g.tick(11_760), ActivityDecision::PowerOff);
    }

    #[test]
    fn extend_resets_recent_input_and_prompt_state() {
        let mut g = UserActivityGuard::new(10_000);
        g.tick(9_950);
        g.extend(9_950).unwrap();
        // После продления недавний ввод не отменяет новое окно, а окно
        // подтверждения перезапускается штатно.
        assert_eq!(g.record_input(9_955), InputOutcome::Recorded);
        assert!(matches!(g.tick(11_690), ActivityDecision::Prompt { .. }));
    }

    #[test]
    fn explicit_cancel_and_errors() {
        let mut g = UserActivityGuard::new(5_000);
        g.cancel().expect("cancel");
        assert!(g.is_canceled());
        assert_eq!(g.tick(5_000), ActivityDecision::Canceled);
        assert!(g.extend(4_990).is_err());
        assert_eq!(g.record_input(4_995), InputOutcome::Ignored);

        let mut g = UserActivityGuard::new(1_000);
        assert_eq!(g.tick(1_000), ActivityDecision::PowerOff);
        assert!(g.cancel().is_err());
        assert!(g.extend(1_000).is_err());
    }

    #[test]
    fn activity_60s_before_end_cancels_wake_session() {
        // Сценарий Stop-Gate 3: движение мыши за 60 с до конца окна отменяет сон.
        let mut g = UserActivityGuard::new(3_600);
        assert!(matches!(g.tick(3_539), ActivityDecision::Armed { .. }));
        assert_eq!(g.record_input(3_540), InputOutcome::CanceledAutoShutdown);
        assert_eq!(g.tick(3_600), ActivityDecision::Canceled);
    }
}
