//! Token bucket / FLOOD_WAIT backoff и суточная квота 30 ГиБ.

/// Суточная квота по умолчанию: 30 ГиБ (30 × 1024³ байт).
pub const DEFAULT_DAILY_QUOTA_BYTES: u64 = 30 * 1024 * 1024 * 1024;
/// Базовая задержка экспоненциального backoff при сетевых ошибках (секунды).
pub const BASE_BACKOFF_SECS: u64 = 1;
/// Максимальная задержка backoff (секунды).
pub const MAX_BACKOFF_SECS: u64 = 300;

/// Token bucket для запросов к Telegram (с поддержкой FLOOD_WAIT-паузы).
#[derive(Debug, Clone, PartialEq)]
pub struct TokenBucket {
    capacity: f64,
    tokens: f64,
    refill_per_ms: f64,
    last_update_ms: u64,
    blocked_until_ms: u64,
}

impl TokenBucket {
    /// `requests_per_minute` > 0, `burst` ≥ 1.
    pub fn new(requests_per_minute: u32, burst: u32) -> Result<Self, crate::TgError> {
        if requests_per_minute == 0 || burst == 0 {
            return Err(crate::TgError::InvalidQuota(
                "requests_per_minute и burst должны быть > 0".into(),
            ));
        }
        Ok(Self {
            capacity: f64::from(burst),
            tokens: f64::from(burst),
            refill_per_ms: f64::from(requests_per_minute) / 60_000.0,
            last_update_ms: 0,
            blocked_until_ms: 0,
        })
    }

    pub fn capacity(&self) -> u32 {
        self.capacity as u32
    }

    pub fn available_tokens(&self) -> f64 {
        self.tokens
    }

    pub fn is_blocked(&self, now_ms: u64) -> bool {
        now_ms < self.blocked_until_ms
    }

    fn refill(&mut self, now_ms: u64) {
        if now_ms > self.last_update_ms {
            let elapsed = (now_ms - self.last_update_ms) as f64;
            self.tokens = (self.tokens + elapsed * self.refill_per_ms).min(self.capacity);
            self.last_update_ms = now_ms;
        }
    }

    /// Списать одну единицу (запрос). Во время FLOOD_WAIT-паузы — `false`.
    pub fn try_acquire(&mut self, now_ms: u64) -> bool {
        if now_ms < self.blocked_until_ms {
            return false;
        }
        self.refill(now_ms);
        if self.tokens + f64::EPSILON >= 1.0 {
            self.tokens = (self.tokens - 1.0).max(0.0);
            true
        } else {
            false
        }
    }

    /// Сервер вернул FLOOD_WAIT `seconds`: блокируем корзину и обнуляем токены.
    pub fn on_flood_wait(&mut self, now_ms: u64, seconds: u64) {
        let wait_ms = seconds.saturating_mul(1000);
        let until = now_ms.saturating_add(wait_ms);
        if until > self.blocked_until_ms {
            self.blocked_until_ms = until;
        }
        self.tokens = 0.0;
        self.last_update_ms = self.last_update_ms.max(now_ms);
    }

    /// Через сколько миллисекунд можно повторить запрос.
    pub fn retry_after_ms(&self, now_ms: u64) -> u64 {
        let blocked = self.blocked_until_ms.saturating_sub(now_ms);
        if blocked > 0 {
            return blocked;
        }
        if self.tokens + f64::EPSILON >= 1.0 {
            return 0;
        }
        let missing = 1.0 - self.tokens;
        let ms = (missing / self.refill_per_ms).ceil() as u64;
        ms.max(1)
    }
}

/// Стратегия задержек: FLOOD_WAIT от сервера или экспоненциальный backoff.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FloodWaitBackoff {
    pub base_delay_secs: u64,
    pub max_delay_secs: u64,
}

impl Default for FloodWaitBackoff {
    fn default() -> Self {
        Self {
            base_delay_secs: BASE_BACKOFF_SECS,
            max_delay_secs: MAX_BACKOFF_SECS,
        }
    }
}

impl FloodWaitBackoff {
    /// Задержка перед повтором.
    ///
    /// * `flood_wait_secs = Some(w)` — серверное требование (минимум 1 с);
    /// * `None` — экспоненциальный backoff `base * 2^attempt`, ограниченный
    ///   `max_delay_secs`.
    pub fn delay_secs(&self, flood_wait_secs: Option<u64>, attempt: u32) -> u64 {
        match flood_wait_secs {
            Some(wait) => wait.max(1),
            None => {
                let exp = attempt.min(32);
                let factor = 1u64.checked_shl(exp).unwrap_or(u64::MAX);
                self.base_delay_secs
                    .saturating_mul(factor)
                    .clamp(1, self.max_delay_secs.max(1))
            }
        }
    }
}

/// Ошибка суточной квоты.
#[derive(Debug, Clone, PartialEq, Eq, thiserror::Error)]
pub enum QuotaError {
    #[error(
        "суточная квота превышена: использовано {used} из {limit}, запрошено {requested} байт"
    )]
    Exceeded {
        limit: u64,
        used: u64,
        requested: u64,
    },
    #[error("некорректный лимит квоты: {0}")]
    InvalidLimit(u64),
}

/// Суточная квота трафика с автоматическим сбросом при смене UTC-дня.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DailyQuota {
    limit_bytes: u64,
    day: Option<i64>,
    used_bytes: u64,
}

impl DailyQuota {
    /// Создать квоту (лимит > 0).
    pub fn new(limit_bytes: u64) -> Result<Self, QuotaError> {
        if limit_bytes == 0 {
            return Err(QuotaError::InvalidLimit(0));
        }
        Ok(Self {
            limit_bytes,
            day: None,
            used_bytes: 0,
        })
    }

    /// Квота по умолчанию 30 ГиБ.
    pub fn default_quota() -> Self {
        Self::new(DEFAULT_DAILY_QUOTA_BYTES).expect("лимит по умолчанию > 0")
    }

    pub fn limit_bytes(&self) -> u64 {
        self.limit_bytes
    }

    /// Номер UTC-дня для Unix-времени (секунды).
    pub fn day_for(unix_secs: i64) -> i64 {
        unix_secs.div_euclid(86_400)
    }

    fn roll_day(&mut self, now_secs: i64) {
        let day = Self::day_for(now_secs);
        if self.day != Some(day) {
            self.day = Some(day);
            self.used_bytes = 0;
        }
    }

    /// Использовано байт в текущие сутки (с учётом сброса дня).
    pub fn used_bytes(&mut self, now_secs: i64) -> u64 {
        self.roll_day(now_secs);
        self.used_bytes
    }

    /// Остаток квоты (с учётом сброса дня).
    pub fn remaining_bytes(&mut self, now_secs: i64) -> u64 {
        self.roll_day(now_secs);
        self.limit_bytes.saturating_sub(self.used_bytes)
    }

    /// Списать `bytes` из суточной квоты.
    pub fn try_consume(&mut self, now_secs: i64, bytes: u64) -> Result<u64, QuotaError> {
        self.roll_day(now_secs);
        let Some(new_used) = self.used_bytes.checked_add(bytes) else {
            return Err(QuotaError::Exceeded {
                limit: self.limit_bytes,
                used: self.used_bytes,
                requested: bytes,
            });
        };
        if new_used > self.limit_bytes {
            return Err(QuotaError::Exceeded {
                limit: self.limit_bytes,
                used: self.used_bytes,
                requested: bytes,
            });
        }
        self.used_bytes = new_used;
        Ok(self.limit_bytes - new_used)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn token_bucket_basic_and_refill() {
        let mut b = TokenBucket::new(60, 2).unwrap(); // 1 запрос/с, burst 2
        assert_eq!(b.capacity(), 2);
        assert!(b.try_acquire(1_000));
        assert!(b.try_acquire(1_000));
        assert!(!b.try_acquire(1_000));
        assert_eq!(b.retry_after_ms(1_000), 1_000);
        assert!(b.try_acquire(2_000));
        assert!(!b.try_acquire(2_000));
        // Часы назад безопасны.
        assert!(!b.try_acquire(500));
        assert!(b.try_acquire(5_000_000));
        assert_eq!(b.available_tokens(), 1.0);
        assert!(TokenBucket::new(0, 1).is_err());
        assert!(TokenBucket::new(1, 0).is_err());
    }

    #[test]
    fn flood_wait_blocks_and_clears_tokens() {
        let mut b = TokenBucket::new(600, 5).unwrap();
        b.on_flood_wait(1_000, 10);
        assert!(b.is_blocked(1_000));
        assert!(b.is_blocked(10_999));
        assert!(!b.try_acquire(5_000));
        assert_eq!(b.retry_after_ms(5_000), 6_000);
        // После окончания паузы токены восстановились.
        assert!(!b.is_blocked(11_000));
        assert!(b.try_acquire(11_000));
        // Повторный меньший FLOOD_WAIT не сокращает паузу.
        b.on_flood_wait(20_000, 30);
        b.on_flood_wait(20_001, 5);
        assert!(b.is_blocked(49_999));
        assert!(!b.is_blocked(50_000));
    }

    #[test]
    fn flood_wait_backoff_strategy() {
        let b = FloodWaitBackoff::default();
        assert_eq!(b.delay_secs(Some(45), 0), 45);
        assert_eq!(b.delay_secs(Some(0), 0), 1);
        assert_eq!(b.delay_secs(None, 0), 1);
        assert_eq!(b.delay_secs(None, 1), 2);
        assert_eq!(b.delay_secs(None, 2), 4);
        assert_eq!(b.delay_secs(None, 8), 256);
        assert_eq!(b.delay_secs(None, 9), 300);
        assert_eq!(b.delay_secs(None, 1000), 300);
        let custom = FloodWaitBackoff {
            base_delay_secs: 3,
            max_delay_secs: 10,
        };
        assert_eq!(custom.delay_secs(None, 0), 3);
        assert_eq!(custom.delay_secs(None, 1), 6);
        assert_eq!(custom.delay_secs(None, 2), 10);
    }

    #[test]
    fn daily_quota_default_and_consumption() {
        assert_eq!(DEFAULT_DAILY_QUOTA_BYTES, 32_212_254_720);
        let mut q = DailyQuota::default_quota();
        assert_eq!(q.limit_bytes(), 30 * 1024 * 1024 * 1024);
        let day = 1_800_000_000i64;
        assert_eq!(q.try_consume(day, 10_000_000_000).unwrap(), 22_212_254_720);
        assert_eq!(q.used_bytes(day), 10_000_000_000);
        assert_eq!(q.remaining_bytes(day), 22_212_254_720);
        let rest = q.try_consume(day, 22_212_254_720).unwrap();
        assert_eq!(rest, 0);
        assert!(matches!(
            q.try_consume(day, 1),
            Err(QuotaError::Exceeded { requested: 1, .. })
        ));
        assert!(q.try_consume(day, 0).is_ok());
    }

    #[test]
    fn quota_resets_next_utc_day_and_is_configurable() {
        let mut q = DailyQuota::new(1_000).unwrap();
        assert!(DailyQuota::new(0).is_err());
        let day0 = 86_400 * 10 + 100;
        let day1 = 86_400 * 11 + 5;
        assert_eq!(q.try_consume(day0, 800).unwrap(), 200);
        assert!(q.try_consume(day0, 201).is_err());
        // Тот же день — квота не сброшена.
        assert!(q.try_consume(day0 + 50, 150).is_ok());
        assert!(q.try_consume(day0 + 60, 100).is_err());
        // Новый UTC-день — сброс.
        assert_eq!(q.used_bytes(day1), 0);
        assert_eq!(q.try_consume(day1, 1_000).unwrap(), 0);
        assert!(q.try_consume(day1, 1).is_err());
        // Отрицательное время (до 1970) не паникует.
        assert_eq!(DailyQuota::day_for(-1), -1);
    }

    #[test]
    fn quota_overflow_is_rejected() {
        let mut q = DailyQuota::new(u64::MAX).unwrap();
        assert!(q.try_consume(0, u64::MAX).is_ok());
        assert!(matches!(
            q.try_consume(0, 1),
            Err(QuotaError::Exceeded { .. })
        ));
        let mut q2 = DailyQuota::new(100).unwrap();
        assert!(q2.try_consume(0, u64::MAX).is_err());
        assert_eq!(q2.used_bytes(0), 0);
    }
}
