//! Голосовой Push-to-Talk: конечный автомат `Idle → Listening → Processing →
//! Speaking` с таймаутами, отменой и barge-in.

use crate::AgentError;

/// Минимальное удержание кнопки (мс); более короткое нажатие отменяется.
pub const MIN_HOLD_MS: u64 = 150;
/// Максимальная длительность записи (30 с) → авто-отправка в STT.
pub const MAX_LISTEN_MS: u64 = 30_000;
/// Таймаут обработки STT/LLM/маршрутизатора (15 с).
pub const PROCESSING_TIMEOUT_MS: u64 = 15_000;
/// Таймаут воспроизведения TTS (120 с).
pub const SPEAKING_TIMEOUT_MS: u64 = 120_000;

/// Состояние PTT.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PttState {
    Idle,
    Listening,
    Processing,
    Speaking,
}

/// Входные события.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PttEvent {
    Press,
    Release,
    ResultReady,
    PlaybackFinished,
    Cancel,
    Tick,
}

/// Побочные эффекты для аудио/сети.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PttEffect {
    StartRecording,
    CancelRecording,
    StopRecording,
    SendToStt { duration_ms: u64 },
    CancelStt,
    PlayTts,
    StopTts,
}

/// Таймауты PTT.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PttConfig {
    pub min_hold_ms: u64,
    pub max_listen_ms: u64,
    pub processing_timeout_ms: u64,
    pub speaking_timeout_ms: u64,
}

impl Default for PttConfig {
    fn default() -> Self {
        Self {
            min_hold_ms: MIN_HOLD_MS,
            max_listen_ms: MAX_LISTEN_MS,
            processing_timeout_ms: PROCESSING_TIMEOUT_MS,
            speaking_timeout_ms: SPEAKING_TIMEOUT_MS,
        }
    }
}

impl PttConfig {
    fn validate(&self) -> Result<(), AgentError> {
        if self.max_listen_ms == 0
            || self.processing_timeout_ms == 0
            || self.speaking_timeout_ms == 0
        {
            return Err(AgentError::InvalidParam("таймауты должны быть > 0".into()));
        }
        if self.min_hold_ms > self.max_listen_ms {
            return Err(AgentError::InvalidParam(
                "min_hold_ms не может превышать max_listen_ms".into(),
            ));
        }
        Ok(())
    }
}

/// Автомат голосового ввода.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct VoicePtt {
    config: PttConfig,
    state: PttState,
    listen_started_ms: u64,
    state_started_ms: u64,
}

impl VoicePtt {
    pub fn new(config: PttConfig) -> Result<Self, AgentError> {
        config.validate()?;
        Ok(Self {
            config,
            state: PttState::Idle,
            listen_started_ms: 0,
            state_started_ms: 0,
        })
    }

    pub fn with_defaults() -> Self {
        Self::new(PttConfig::default()).expect("конфигурация по умолчанию валидна")
    }

    pub fn state(&self) -> PttState {
        self.state
    }

    pub fn config(&self) -> &PttConfig {
        &self.config
    }

    fn reset_to_idle(&mut self) {
        self.state = PttState::Idle;
        self.listen_started_ms = 0;
        self.state_started_ms = 0;
    }

    fn start_listening(&mut self, now_ms: u64) {
        self.state = PttState::Listening;
        self.listen_started_ms = now_ms;
        self.state_started_ms = now_ms;
    }

    /// Обработать событие; вернуть список эффектов.
    pub fn handle(&mut self, event: PttEvent, now_ms: u64) -> Result<Vec<PttEffect>, AgentError> {
        match event {
            PttEvent::Cancel => {
                let mut effects = Vec::new();
                match self.state {
                    PttState::Idle => {}
                    PttState::Listening => effects.push(PttEffect::CancelRecording),
                    PttState::Processing => effects.push(PttEffect::CancelStt),
                    PttState::Speaking => effects.push(PttEffect::StopTts),
                }
                self.reset_to_idle();
                Ok(effects)
            }
            PttEvent::Tick => Ok(self.tick(now_ms)),
            PttEvent::Press => match self.state {
                PttState::Idle => {
                    self.start_listening(now_ms);
                    Ok(vec![PttEffect::StartRecording])
                }
                PttState::Listening => Err(AgentError::InvalidTransition(
                    "Press во время Listening (кнопка уже нажата)".into(),
                )),
                PttState::Processing => {
                    // Barge-in: отменяем ожидание ответа и начинаем новую запись.
                    self.start_listening(now_ms);
                    Ok(vec![PttEffect::CancelStt, PttEffect::StartRecording])
                }
                PttState::Speaking => {
                    // Barge-in: прерываем озвучку и начинаем новую запись.
                    self.start_listening(now_ms);
                    Ok(vec![PttEffect::StopTts, PttEffect::StartRecording])
                }
            },
            PttEvent::Release => match self.state {
                PttState::Idle => Err(AgentError::InvalidTransition(
                    "Release в состоянии Idle".into(),
                )),
                PttState::Listening => {
                    let held = now_ms.saturating_sub(self.listen_started_ms);
                    if held < self.config.min_hold_ms {
                        self.reset_to_idle();
                        Ok(vec![PttEffect::CancelRecording])
                    } else {
                        self.state = PttState::Processing;
                        self.state_started_ms = now_ms;
                        Ok(vec![
                            PttEffect::StopRecording,
                            PttEffect::SendToStt { duration_ms: held },
                        ])
                    }
                }
                // Запоздалый Release после авто-отправки/озвучки игнорируется.
                PttState::Processing | PttState::Speaking => Ok(Vec::new()),
            },
            PttEvent::ResultReady => match self.state {
                PttState::Processing => {
                    self.state = PttState::Speaking;
                    self.state_started_ms = now_ms;
                    Ok(vec![PttEffect::PlayTts])
                }
                PttState::Speaking => Ok(Vec::new()), // дубликат результата
                other => Err(AgentError::InvalidTransition(format!(
                    "ResultReady в состоянии {other:?}"
                ))),
            },
            PttEvent::PlaybackFinished => match self.state {
                PttState::Speaking => {
                    self.reset_to_idle();
                    Ok(Vec::new())
                }
                other => Err(AgentError::InvalidTransition(format!(
                    "PlaybackFinished в состоянии {other:?}"
                ))),
            },
        }
    }

    /// Проверить таймауты текущего состояния.
    pub fn tick(&mut self, now_ms: u64) -> Vec<PttEffect> {
        match self.state {
            PttState::Idle => Vec::new(),
            PttState::Listening => {
                let elapsed = now_ms.saturating_sub(self.listen_started_ms);
                if elapsed >= self.config.max_listen_ms {
                    self.state = PttState::Processing;
                    self.state_started_ms = now_ms;
                    vec![
                        PttEffect::StopRecording,
                        PttEffect::SendToStt {
                            duration_ms: elapsed,
                        },
                    ]
                } else {
                    Vec::new()
                }
            }
            PttState::Processing => {
                let elapsed = now_ms.saturating_sub(self.state_started_ms);
                if elapsed >= self.config.processing_timeout_ms {
                    self.reset_to_idle();
                    vec![PttEffect::CancelStt]
                } else {
                    Vec::new()
                }
            }
            PttState::Speaking => {
                let elapsed = now_ms.saturating_sub(self.state_started_ms);
                if elapsed >= self.config.speaking_timeout_ms {
                    self.reset_to_idle();
                    vec![PttEffect::StopTts]
                } else {
                    Vec::new()
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_validation_and_constants() {
        assert!(VoicePtt::new(PttConfig::default()).is_ok());
        let cfg = PttConfig::default();
        assert_eq!(cfg.min_hold_ms, 150);
        assert_eq!(cfg.max_listen_ms, 30_000);
        assert_eq!(cfg.processing_timeout_ms, 15_000);
        assert_eq!(cfg.speaking_timeout_ms, 120_000);
        let bad = PttConfig {
            max_listen_ms: 0,
            ..cfg
        };
        assert!(VoicePtt::new(bad).is_err());
        let bad = PttConfig {
            min_hold_ms: 40_000,
            ..cfg
        };
        assert!(VoicePtt::new(bad).is_err());
        let ptt = VoicePtt::with_defaults();
        assert_eq!(ptt.state(), PttState::Idle);
        assert_eq!(ptt.config(), &PttConfig::default());
    }

    #[test]
    fn normal_ptt_cycle() {
        let mut ptt = VoicePtt::with_defaults();
        assert_eq!(
            ptt.handle(PttEvent::Press, 1_000).unwrap(),
            vec![PttEffect::StartRecording]
        );
        assert_eq!(ptt.state(), PttState::Listening);
        // Отпускание через 500 мс → отправка в STT.
        assert_eq!(
            ptt.handle(PttEvent::Release, 1_500).unwrap(),
            vec![
                PttEffect::StopRecording,
                PttEffect::SendToStt { duration_ms: 500 }
            ]
        );
        assert_eq!(ptt.state(), PttState::Processing);
        // Результат готов → озвучка.
        assert_eq!(
            ptt.handle(PttEvent::ResultReady, 2_500).unwrap(),
            vec![PttEffect::PlayTts]
        );
        assert_eq!(ptt.state(), PttState::Speaking);
        // Озвучка завершена → Idle.
        assert_eq!(
            ptt.handle(PttEvent::PlaybackFinished, 4_000).unwrap(),
            Vec::<PttEffect>::new()
        );
        assert_eq!(ptt.state(), PttState::Idle);
    }

    #[test]
    fn short_tap_is_cancelled() {
        let mut ptt = VoicePtt::with_defaults();
        ptt.handle(PttEvent::Press, 100).unwrap();
        // 149 мс < 150 мс → отмена.
        let effects = ptt.handle(PttEvent::Release, 249).unwrap();
        assert_eq!(effects, vec![PttEffect::CancelRecording]);
        assert_eq!(ptt.state(), PttState::Idle);
        // Ровно 150 мс — уже валидное удержание.
        ptt.handle(PttEvent::Press, 300).unwrap();
        assert_eq!(
            ptt.handle(PttEvent::Release, 450).unwrap(),
            vec![
                PttEffect::StopRecording,
                PttEffect::SendToStt { duration_ms: 150 }
            ]
        );
    }

    #[test]
    fn listening_timeout_auto_sends_to_stt() {
        let mut ptt = VoicePtt::with_defaults();
        ptt.handle(PttEvent::Press, 0).unwrap();
        assert!(ptt.tick(29_999).is_empty());
        assert_eq!(ptt.state(), PttState::Listening);
        assert_eq!(
            ptt.handle(PttEvent::Tick, 30_000).unwrap(),
            vec![
                PttEffect::StopRecording,
                PttEffect::SendToStt {
                    duration_ms: 30_000
                }
            ]
        );
        assert_eq!(ptt.state(), PttState::Processing);
        // Запоздалый Release игнорируется.
        assert_eq!(
            ptt.handle(PttEvent::Release, 30_100).unwrap(),
            Vec::<PttEffect>::new()
        );
        assert_eq!(ptt.state(), PttState::Processing);
    }

    #[test]
    fn processing_and_speaking_timeouts_reset_to_idle() {
        let mut ptt = VoicePtt::with_defaults();
        ptt.handle(PttEvent::Press, 0).unwrap();
        ptt.handle(PttEvent::Release, 500).unwrap();
        assert!(ptt.tick(15_499).is_empty());
        assert_eq!(ptt.tick(15_500), vec![PttEffect::CancelStt]);
        assert_eq!(ptt.state(), PttState::Idle);

        ptt.handle(PttEvent::Press, 20_000).unwrap();
        ptt.handle(PttEvent::Release, 21_000).unwrap();
        ptt.handle(PttEvent::ResultReady, 22_000).unwrap();
        assert_eq!(ptt.state(), PttState::Speaking);
        assert!(ptt.tick(141_999).is_empty());
        assert_eq!(ptt.tick(142_000), vec![PttEffect::StopTts]);
        assert_eq!(ptt.state(), PttState::Idle);
    }

    #[test]
    fn cancel_in_every_state() {
        let mut ptt = VoicePtt::with_defaults();
        // Idle.
        assert_eq!(
            ptt.handle(PttEvent::Cancel, 0).unwrap(),
            Vec::<PttEffect>::new()
        );
        assert_eq!(ptt.state(), PttState::Idle);
        // Listening.
        ptt.handle(PttEvent::Press, 10).unwrap();
        assert_eq!(
            ptt.handle(PttEvent::Cancel, 20).unwrap(),
            vec![PttEffect::CancelRecording]
        );
        assert_eq!(ptt.state(), PttState::Idle);
        // Processing.
        ptt.handle(PttEvent::Press, 30).unwrap();
        ptt.handle(PttEvent::Release, 300).unwrap();
        assert_eq!(
            ptt.handle(PttEvent::Cancel, 310).unwrap(),
            vec![PttEffect::CancelStt]
        );
        assert_eq!(ptt.state(), PttState::Idle);
        // Speaking.
        ptt.handle(PttEvent::Press, 400).unwrap();
        ptt.handle(PttEvent::Release, 700).unwrap();
        ptt.handle(PttEvent::ResultReady, 800).unwrap();
        assert_eq!(
            ptt.handle(PttEvent::Cancel, 900).unwrap(),
            vec![PttEffect::StopTts]
        );
        assert_eq!(ptt.state(), PttState::Idle);
    }

    #[test]
    fn barge_in_during_processing_and_speaking() {
        let mut ptt = VoicePtt::with_defaults();
        ptt.handle(PttEvent::Press, 0).unwrap();
        ptt.handle(PttEvent::Release, 500).unwrap();
        assert_eq!(ptt.state(), PttState::Processing);
        // Новое нажатие отменяет STT и начинает запись.
        assert_eq!(
            ptt.handle(PttEvent::Press, 600).unwrap(),
            vec![PttEffect::CancelStt, PttEffect::StartRecording]
        );
        assert_eq!(ptt.state(), PttState::Listening);
        ptt.handle(PttEvent::Release, 1_200).unwrap();
        ptt.handle(PttEvent::ResultReady, 1_500).unwrap();
        assert_eq!(ptt.state(), PttState::Speaking);
        // Новое нажатие прерывает озвучку.
        assert_eq!(
            ptt.handle(PttEvent::Press, 2_000).unwrap(),
            vec![PttEffect::StopTts, PttEffect::StartRecording]
        );
        assert_eq!(ptt.state(), PttState::Listening);
        // Таймер записи отсчитывается от нового нажатия.
        ptt.handle(PttEvent::Release, 2_400).unwrap();
        assert_eq!(
            ptt.handle(PttEvent::ResultReady, 2_600).unwrap(),
            vec![PttEffect::PlayTts]
        );
    }

    #[test]
    fn invalid_transitions_return_errors() {
        let mut ptt = VoicePtt::with_defaults();
        assert!(ptt.handle(PttEvent::Release, 0).is_err());
        assert!(ptt.handle(PttEvent::ResultReady, 0).is_err());
        assert!(ptt.handle(PttEvent::PlaybackFinished, 0).is_err());

        ptt.handle(PttEvent::Press, 10).unwrap();
        assert!(ptt.handle(PttEvent::Press, 20).is_err()); // повторное нажатие
        assert!(ptt.handle(PttEvent::ResultReady, 30).is_err());
        assert!(ptt.handle(PttEvent::PlaybackFinished, 40).is_err());

        ptt.handle(PttEvent::Release, 500).unwrap();
        assert!(ptt.handle(PttEvent::PlaybackFinished, 600).is_err());
        ptt.handle(PttEvent::ResultReady, 700).unwrap();
        assert!(ptt.handle(PttEvent::ResultReady, 800).is_ok()); // дубликат игнорируется
        assert!(ptt.handle(PttEvent::Cancel, 900).is_ok());
        assert_eq!(ptt.state(), PttState::Idle);
    }
}
