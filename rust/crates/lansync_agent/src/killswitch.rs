//! Kill-Switch: тройное нажатие Esc за окно, Ctrl+Shift+Esc и резкое движение
//! мыши мгновенно прерывают сценарий помощника.

use std::collections::VecDeque;

use crate::AgentError;

/// Клавиша, интересующая детектор.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Key {
    Escape,
    Other,
}

/// Модификаторы клавиатуры.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Modifiers {
    pub ctrl: bool,
    pub shift: bool,
    pub alt: bool,
}

/// Событие клавиатуры.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct KeyEvent {
    pub key: Key,
    pub pressed: bool,
    pub repeat: bool,
    pub modifiers: Modifiers,
    pub time_ms: u64,
}

/// Причина срабатывания Kill-Switch.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum KillReason {
    EscTriple,
    CtrlShiftEsc,
    MouseJump,
}

/// Настройки детектора.
#[derive(Debug, Clone, PartialEq)]
pub struct KillSwitchConfig {
    pub esc_presses_required: usize,
    pub esc_window_ms: u64,
    pub mouse_jump_speed_px_per_sec: f32,
    pub mouse_jump_min_distance_px: f32,
    pub mouse_jump_window_ms: u64,
}

impl Default for KillSwitchConfig {
    fn default() -> Self {
        Self {
            esc_presses_required: 3,
            esc_window_ms: 2_000,
            mouse_jump_speed_px_per_sec: 3_000.0,
            mouse_jump_min_distance_px: 400.0,
            mouse_jump_window_ms: 150,
        }
    }
}

impl KillSwitchConfig {
    fn validate(&self) -> Result<(), AgentError> {
        if self.esc_presses_required == 0 {
            return Err(AgentError::InvalidParam(
                "esc_presses_required должен быть >= 1".into(),
            ));
        }
        if self.esc_window_ms == 0 {
            return Err(AgentError::InvalidParam(
                "esc_window_ms должен быть > 0".into(),
            ));
        }
        if !self.mouse_jump_speed_px_per_sec.is_finite()
            || self.mouse_jump_speed_px_per_sec <= 0.0
            || !self.mouse_jump_min_distance_px.is_finite()
            || self.mouse_jump_min_distance_px <= 0.0
            || self.mouse_jump_window_ms == 0
        {
            return Err(AgentError::InvalidParam(
                "некорректные параметры детектора движения мыши".into(),
            ));
        }
        Ok(())
    }
}

/// Детектор Kill-Switch.
#[derive(Debug, Clone)]
pub struct KillSwitchDetector {
    config: KillSwitchConfig,
    esc_times: VecDeque<u64>,
    last_mouse: Option<(f32, f32, u64)>,
    triggered: Option<KillReason>,
}

impl KillSwitchDetector {
    pub fn new(config: KillSwitchConfig) -> Result<Self, AgentError> {
        config.validate()?;
        Ok(Self {
            config,
            esc_times: VecDeque::new(),
            last_mouse: None,
            triggered: None,
        })
    }

    pub fn with_defaults() -> Self {
        Self::new(KillSwitchConfig::default()).expect("конфигурация по умолчанию валидна")
    }

    pub fn config(&self) -> &KillSwitchConfig {
        &self.config
    }

    pub fn is_triggered(&self) -> bool {
        self.triggered.is_some()
    }

    pub fn reason(&self) -> Option<KillReason> {
        self.triggered
    }

    fn trigger(&mut self, reason: KillReason) -> Option<KillReason> {
        self.triggered = Some(reason);
        Some(reason)
    }

    /// Обработать событие клавиатуры. Возвращает причину, если Kill-Switch
    /// сработал именно на этом событии.
    pub fn on_key_event(&mut self, event: KeyEvent) -> Option<KillReason> {
        if self.triggered.is_some() || !event.pressed || event.repeat {
            return None;
        }
        if event.key != Key::Escape {
            return None;
        }
        if event.modifiers.ctrl && event.modifiers.shift {
            return self.trigger(KillReason::CtrlShiftEsc);
        }
        // Для счётчика Esc учитываем только «чистый» Esc без модификаторов.
        if event.modifiers.ctrl || event.modifiers.shift || event.modifiers.alt {
            return None;
        }
        while let Some(front) = self.esc_times.front() {
            if event.time_ms.saturating_sub(*front) > self.config.esc_window_ms {
                self.esc_times.pop_front();
            } else {
                break;
            }
        }
        self.esc_times.push_back(event.time_ms);
        if self.esc_times.len() >= self.config.esc_presses_required {
            return self.trigger(KillReason::EscTriple);
        }
        None
    }

    /// Удобная обёртка над `on_key_event` без флага повтора.
    pub fn on_key(
        &mut self,
        key: Key,
        pressed: bool,
        modifiers: Modifiers,
        now_ms: u64,
    ) -> Option<KillReason> {
        self.on_key_event(KeyEvent {
            key,
            pressed,
            repeat: false,
            modifiers,
            time_ms: now_ms,
        })
    }

    /// Обработать движение мыши; резкий скачок (скорость и дистанция в окне)
    /// срабатывает как Kill-Switch.
    pub fn on_mouse_move(
        &mut self,
        x: f32,
        y: f32,
        now_ms: u64,
    ) -> Result<Option<KillReason>, AgentError> {
        if !x.is_finite() || !y.is_finite() {
            return Err(AgentError::InvalidCoordinates(
                "координаты мыши должны быть конечными".into(),
            ));
        }
        if self.triggered.is_some() {
            return Ok(None);
        }
        let Some((last_x, last_y, last_t)) = self.last_mouse else {
            self.last_mouse = Some((x, y, now_ms));
            return Ok(None);
        };
        let dx = f64::from(x - last_x);
        let dy = f64::from(y - last_y);
        let distance = (dx * dx + dy * dy).sqrt();
        let dt_ms = now_ms.saturating_sub(last_t);
        self.last_mouse = Some((x, y, now_ms));
        if dt_ms > self.config.mouse_jump_window_ms {
            return Ok(None);
        }
        if distance < f64::from(self.config.mouse_jump_min_distance_px) {
            return Ok(None);
        }
        let speed = if dt_ms == 0 {
            f64::INFINITY
        } else {
            distance * 1000.0 / dt_ms as f64
        };
        if speed >= f64::from(self.config.mouse_jump_speed_px_per_sec) {
            return Ok(self.trigger(KillReason::MouseJump));
        }
        Ok(None)
    }

    /// Сбросить срабатывание и буферы (новый сценарий).
    pub fn reset(&mut self) {
        self.esc_times.clear();
        self.last_mouse = None;
        self.triggered = None;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn esc(t: u64) -> KeyEvent {
        KeyEvent {
            key: Key::Escape,
            pressed: true,
            repeat: false,
            modifiers: Modifiers::default(),
            time_ms: t,
        }
    }

    fn esc_release(t: u64) -> KeyEvent {
        KeyEvent {
            pressed: false,
            ..esc(t)
        }
    }

    #[test]
    fn config_validation() {
        assert!(KillSwitchDetector::new(KillSwitchConfig::default()).is_ok());
        let bad = KillSwitchConfig {
            esc_presses_required: 0,
            ..Default::default()
        };
        assert!(KillSwitchDetector::new(bad).is_err());
        let bad = KillSwitchConfig {
            esc_window_ms: 0,
            ..Default::default()
        };
        assert!(KillSwitchDetector::new(bad).is_err());
        let bad = KillSwitchConfig {
            mouse_jump_speed_px_per_sec: 0.0,
            ..Default::default()
        };
        assert!(KillSwitchDetector::new(bad).is_err());
        let bad = KillSwitchConfig {
            mouse_jump_window_ms: 0,
            ..Default::default()
        };
        assert!(KillSwitchDetector::new(bad).is_err());
    }

    #[test]
    fn esc_triple_within_window_triggers() {
        let mut det = KillSwitchDetector::with_defaults();
        assert_eq!(det.on_key_event(esc(100)), None);
        assert_eq!(det.on_key_event(esc_release(110)), None);
        assert_eq!(det.on_key_event(esc(500)), None);
        assert!(!det.is_triggered());
        assert_eq!(det.on_key_event(esc(1_500)), Some(KillReason::EscTriple));
        assert!(det.is_triggered());
        assert_eq!(det.reason(), Some(KillReason::EscTriple));
        // Повторные события после срабатывания игнорируются.
        assert_eq!(det.on_key_event(esc(1_600)), None);
        assert_eq!(det.reason(), Some(KillReason::EscTriple));
    }

    #[test]
    fn esc_triple_outside_window_does_not_trigger() {
        let mut det = KillSwitchDetector::with_defaults();
        assert_eq!(det.on_key_event(esc(0)), None);
        assert_eq!(det.on_key_event(esc(1_000)), None);
        // Третье нажатие в 2001 мс: первое вышло из окна 2000 мс.
        assert_eq!(det.on_key_event(esc(2_001)), None);
        assert!(!det.is_triggered());
        // Четвёртое (в пределах окна от второго и третьего) — срабатывает.
        assert_eq!(det.on_key_event(esc(2_002)), Some(KillReason::EscTriple));
    }

    #[test]
    fn esc_window_boundary_inclusive_and_repeats_ignored() {
        let mut det = KillSwitchDetector::with_defaults();
        det.on_key_event(esc(0));
        det.on_key_event(esc(1_000));
        // Ровно 2000 мс от первого — ещё в окне.
        assert_eq!(det.on_key_event(esc(2_000)), Some(KillReason::EscTriple));

        // Автоповтор не считается отдельными нажатиями.
        let mut det = KillSwitchDetector::with_defaults();
        let repeat = KeyEvent {
            repeat: true,
            ..esc(10)
        };
        assert_eq!(det.on_key_event(repeat), None);
        assert_eq!(det.on_key_event(repeat), None);
        assert_eq!(det.on_key_event(repeat), None);
        assert!(!det.is_triggered());
        // Нажатия без отпускания обычных (не repeat) событий считаются.
        assert_eq!(det.on_key_event(esc(20)), None);
        assert_eq!(det.on_key_event(esc(30)), None);
        assert_eq!(det.on_key_event(esc(40)), Some(KillReason::EscTriple));
    }

    #[test]
    fn ctrl_shift_esc_triggers_immediately() {
        let mut det = KillSwitchDetector::with_defaults();
        let combo = KeyEvent {
            key: Key::Escape,
            pressed: true,
            repeat: false,
            modifiers: Modifiers {
                ctrl: true,
                shift: true,
                alt: false,
            },
            time_ms: 10,
        };
        assert_eq!(det.on_key_event(combo), Some(KillReason::CtrlShiftEsc));
        assert_eq!(det.reason(), Some(KillReason::CtrlShiftEsc));
    }

    #[test]
    fn modified_esc_not_counted_as_plain_esc() {
        let mut det = KillSwitchDetector::with_defaults();
        let ctrl_esc = KeyEvent {
            modifiers: Modifiers {
                ctrl: true,
                ..Default::default()
            },
            ..esc(10)
        };
        assert_eq!(det.on_key_event(ctrl_esc), None);
        assert_eq!(det.on_key_event(ctrl_esc), None);
        assert_eq!(det.on_key_event(ctrl_esc), None);
        assert!(!det.is_triggered());
        // Другие клавиши игнорируются.
        let other = KeyEvent {
            key: Key::Other,
            ..esc(20)
        };
        assert_eq!(det.on_key_event(other), None);
    }

    #[test]
    fn mouse_jump_detection() {
        let mut det = KillSwitchDetector::with_defaults();
        // Первое событие задаёт точку отсчёта.
        assert_eq!(det.on_mouse_move(0.0, 0.0, 0).unwrap(), None);
        // Быстрый скачок 1000 px за 50 мс → 20000 px/s.
        assert_eq!(
            det.on_mouse_move(1_000.0, 0.0, 50).unwrap(),
            Some(KillReason::MouseJump)
        );
        assert!(det.is_triggered());
        assert_eq!(det.reason(), Some(KillReason::MouseJump));
    }

    #[test]
    fn slow_or_small_mouse_moves_do_not_trigger() {
        let mut det = KillSwitchDetector::with_defaults();
        assert_eq!(det.on_mouse_move(0.0, 0.0, 0).unwrap(), None);
        // Маленькое быстрое движение (дистанция < 400 px).
        assert_eq!(det.on_mouse_move(50.0, 0.0, 5).unwrap(), None);
        // Большое, но медленное (500 px за 1000 мс = 500 px/s).
        assert_eq!(det.on_mouse_move(550.0, 0.0, 1_005).unwrap(), None);
        // Слишком долгое окно между сэмплами: скачок 1000 px за 200 мс > 150 мс.
        assert_eq!(det.on_mouse_move(1_550.0, 0.0, 1_205).unwrap(), None);
        assert!(!det.is_triggered());
        // Скачок за допустимое окно 150 мс и достаточную скорость.
        assert_eq!(
            det.on_mouse_move(2_050.0, 0.0, 1_255).unwrap(),
            Some(KillReason::MouseJump)
        );
    }

    #[test]
    fn mouse_zero_dt_and_invalid_coords() {
        let mut det = KillSwitchDetector::with_defaults();
        det.on_mouse_move(0.0, 0.0, 100).unwrap();
        // Нулевой dt при большом прыжке трактуется как бесконечная скорость.
        assert_eq!(
            det.on_mouse_move(1_000.0, 0.0, 100).unwrap(),
            Some(KillReason::MouseJump)
        );
        let mut det = KillSwitchDetector::with_defaults();
        assert!(det.on_mouse_move(f32::NAN, 0.0, 0).is_err());
        assert!(det.on_mouse_move(0.0, f32::INFINITY, 0).is_err());
    }

    #[test]
    fn reset_rearms_detector() {
        let mut det = KillSwitchDetector::with_defaults();
        det.on_key_event(esc(0));
        det.on_key_event(esc(10));
        det.on_key_event(esc(20));
        assert!(det.is_triggered());
        det.reset();
        assert!(!det.is_triggered());
        assert_eq!(det.reason(), None);
        // После сброса счётчик начинается заново: двух Esc недостаточно.
        assert_eq!(det.on_key_event(esc(30)), None);
        assert_eq!(det.on_key_event(esc(40)), None);
        assert_eq!(det.on_key_event(esc(50)), Some(KillReason::EscTriple));
    }
}
