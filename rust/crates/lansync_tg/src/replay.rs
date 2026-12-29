//! Anti-replay защита: порядковый номер (`seq_no`), уникальность nonce и
//! допустимое расхождение часов UTC ±300 секунд.

use std::collections::{HashSet, VecDeque};

/// Допустимое расхождение часов: ±5 минут.
pub const MAX_CLOCK_SKEW_SECS: i64 = 300;
/// Размер окна хранимых nonce по умолчанию.
pub const DEFAULT_NONCE_WINDOW: usize = 256;

/// Ошибка проверки anti-replay.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum ReplayError {
    #[error("просроченное сообщение: возраст {age_secs} с > {max_skew_secs} с")]
    Expired { age_secs: i64, max_skew_secs: i64 },
    #[error("время сообщения в будущем на {skew_secs} с > {max_skew_secs} с")]
    TooFarInFuture { skew_secs: i64, max_skew_secs: i64 },
    #[error("устаревший seq_no {seq_no} (последний принятый {last_seq})")]
    OldSequence { seq_no: u64, last_seq: u64 },
    #[error("повторный seq_no {0}")]
    DuplicateSequence(u64),
    #[error("повторный nonce")]
    DuplicateNonce,
}

/// Состояние anti-replay для одного отправителя/устройства.
#[derive(Debug, Clone)]
pub struct ReplayGuard {
    max_skew_secs: i64,
    last_seq: Option<u64>,
    seen_nonces: HashSet<[u8; 12]>,
    nonce_order: VecDeque<[u8; 12]>,
    nonce_window: usize,
}

impl Default for ReplayGuard {
    fn default() -> Self {
        Self::new()
    }
}

impl ReplayGuard {
    /// Guard со стандартным окном UTC ±300 с и окном nonce 256.
    pub fn new() -> Self {
        Self {
            max_skew_secs: MAX_CLOCK_SKEW_SECS,
            last_seq: None,
            seen_nonces: HashSet::new(),
            nonce_order: VecDeque::new(),
            nonce_window: DEFAULT_NONCE_WINDOW,
        }
    }

    /// Guard с настраиваемым окном часов (секунды, ≥ 0).
    pub fn with_skew(max_skew_secs: i64) -> Self {
        Self {
            max_skew_secs: max_skew_secs.max(0),
            ..Self::new()
        }
    }

    /// Guard с настраиваемым окном хранимых nonce (минимум 1).
    pub fn with_window(mut self, nonce_window: usize) -> Self {
        self.nonce_window = nonce_window.max(1);
        self
    }

    pub fn max_skew_secs(&self) -> i64 {
        self.max_skew_secs
    }

    pub fn last_seq(&self) -> Option<u64> {
        self.last_seq
    }

    pub fn tracked_nonces(&self) -> usize {
        self.seen_nonces.len()
    }

    /// Проверить сообщение и зафиксировать его (при успехе).
    ///
    /// Порядок проверок: временное окно → монотонность `seq_no` →
    /// уникальность nonce. При ошибке состояние не меняется.
    pub fn check_and_record(
        &mut self,
        seq_no: u64,
        nonce: &[u8; 12],
        timestamp_secs: i64,
        now_secs: i64,
    ) -> Result<(), ReplayError> {
        let age = now_secs.saturating_sub(timestamp_secs);
        if age > self.max_skew_secs {
            return Err(ReplayError::Expired {
                age_secs: age,
                max_skew_secs: self.max_skew_secs,
            });
        }
        let future = timestamp_secs.saturating_sub(now_secs);
        if future > self.max_skew_secs {
            return Err(ReplayError::TooFarInFuture {
                skew_secs: future,
                max_skew_secs: self.max_skew_secs,
            });
        }
        if let Some(last) = self.last_seq {
            if seq_no < last {
                return Err(ReplayError::OldSequence {
                    seq_no,
                    last_seq: last,
                });
            }
            if seq_no == last {
                return Err(ReplayError::DuplicateSequence(seq_no));
            }
        }
        if self.seen_nonces.contains(nonce) {
            return Err(ReplayError::DuplicateNonce);
        }
        self.last_seq = Some(seq_no);
        self.seen_nonces.insert(*nonce);
        self.nonce_order.push_back(*nonce);
        while self.nonce_order.len() > self.nonce_window {
            if let Some(old) = self.nonce_order.pop_front() {
                self.seen_nonces.remove(&old);
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn nonce(n: u8) -> [u8; 12] {
        [n; 12]
    }

    #[test]
    fn accepts_in_order_messages() {
        let mut g = ReplayGuard::new();
        assert_eq!(g.max_skew_secs(), 300);
        assert!(g.check_and_record(1, &nonce(1), 1_000, 1_000).is_ok());
        assert_eq!(g.last_seq(), Some(1));
        assert!(g.check_and_record(2, &nonce(2), 1_000, 1_000).is_ok());
        assert!(g.check_and_record(10, &nonce(3), 1_000, 1_000).is_ok());
        assert_eq!(g.last_seq(), Some(10));
        assert_eq!(g.tracked_nonces(), 3);
    }

    #[test]
    fn rejects_duplicate_and_old_sequences() {
        let mut g = ReplayGuard::new();
        g.check_and_record(5, &nonce(1), 1_000, 1_000).unwrap();
        // Повтор того же seq с новым nonce.
        assert_eq!(
            g.check_and_record(5, &nonce(2), 1_000, 1_000),
            Err(ReplayError::DuplicateSequence(5))
        );
        // Старый seq.
        assert_eq!(
            g.check_and_record(4, &nonce(3), 1_000, 1_000),
            Err(ReplayError::OldSequence {
                seq_no: 4,
                last_seq: 5
            })
        );
        // Состояние не изменилось.
        assert_eq!(g.last_seq(), Some(5));
        assert_eq!(g.tracked_nonces(), 1);
    }

    #[test]
    fn rejects_duplicate_nonce_even_with_higher_seq() {
        let mut g = ReplayGuard::new();
        g.check_and_record(1, &nonce(7), 1_000, 1_000).unwrap();
        assert_eq!(
            g.check_and_record(2, &nonce(7), 1_000, 1_000),
            Err(ReplayError::DuplicateNonce)
        );
        assert_eq!(g.last_seq(), Some(1));
    }

    #[test]
    fn utc_window_boundaries() {
        let mut g = ReplayGuard::new();
        // Ровно -300 с — принимается.
        assert!(g.check_and_record(1, &nonce(1), 700, 1_000).is_ok());
        // Ровно +300 с — принимается.
        assert!(g.check_and_record(2, &nonce(2), 1_300, 1_000).is_ok());
        // -301 с — просрочено.
        assert_eq!(
            g.check_and_record(3, &nonce(3), 699, 1_000),
            Err(ReplayError::Expired {
                age_secs: 301,
                max_skew_secs: 300
            })
        );
        // +301 с — слишком в будущем.
        assert_eq!(
            g.check_and_record(4, &nonce(4), 1_301, 1_000),
            Err(ReplayError::TooFarInFuture {
                skew_secs: 301,
                max_skew_secs: 300
            })
        );
        assert_eq!(g.last_seq(), Some(2));
    }

    #[test]
    fn expired_messages_from_the_past_rejected() {
        let mut g = ReplayGuard::new();
        assert!(matches!(
            g.check_and_record(1, &nonce(1), 100, 500),
            Err(ReplayError::Expired { age_secs: 400, .. })
        ));
        // Отклонённое сообщение не фиксирует nonce/seq.
        assert_eq!(g.last_seq(), None);
        assert_eq!(g.tracked_nonces(), 0);
        assert!(g.check_and_record(1, &nonce(1), 200, 500).is_ok());
    }

    #[test]
    fn nonce_window_is_bounded() {
        let mut g = ReplayGuard::new().with_window(2);
        g.check_and_record(1, &nonce(1), 100, 100).unwrap();
        g.check_and_record(2, &nonce(2), 100, 100).unwrap();
        g.check_and_record(3, &nonce(3), 100, 100).unwrap();
        assert_eq!(g.tracked_nonces(), 2);
        // Повтор старого seq всё равно отклоняется монотонностью.
        assert!(matches!(
            g.check_and_record(1, &nonce(1), 100, 100),
            Err(ReplayError::OldSequence { .. })
        ));
        // Nonce вне окна, но с новым seq — уже не в окне, принимается
        // (защита от повтора обеспечивается seq_no).
        assert!(g.check_and_record(4, &nonce(1), 100, 100).is_ok());
    }

    #[test]
    fn custom_skew() {
        let mut g = ReplayGuard::with_skew(10);
        assert!(g.check_and_record(1, &nonce(1), 100, 110).is_ok());
        assert!(g.check_and_record(2, &nonce(2), 100, 111).is_err());
        // Отрицательный skew клампится к 0.
        let mut g = ReplayGuard::with_skew(-5);
        assert_eq!(g.max_skew_secs(), 0);
        assert!(g.check_and_record(1, &nonce(1), 100, 100).is_ok());
        assert!(g.check_and_record(2, &nonce(2), 100, 101).is_err());
    }
}
