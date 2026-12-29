//! Token bucket лимитер скорости (байты/с + всплеск).

use crate::NetError;

/// Token bucket с монотонным временем в миллисекундах.
#[derive(Debug, Clone, PartialEq)]
pub struct TokenBucket {
    capacity: f64,
    tokens: f64,
    refill_per_sec: f64,
    last_update_ms: u64,
}

impl TokenBucket {
    /// Создать лимитер: `rate` единиц/с (например, байт/с), `burst` — размер корзины.
    pub fn new(rate_per_sec: u64, burst: u64) -> Result<Self, NetError> {
        if rate_per_sec == 0 || burst == 0 {
            return Err(NetError::InvalidRateConfig(
                "rate и burst должны быть больше нуля".to_string(),
            ));
        }
        Ok(Self {
            capacity: burst as f64,
            tokens: burst as f64,
            refill_per_sec: rate_per_sec as f64,
            last_update_ms: 0,
        })
    }

    /// Размер корзины в единицах.
    pub fn capacity(&self) -> u64 {
        self.capacity as u64
    }

    /// Текущий запас токенов (с учётом пополнения на момент последнего вызова).
    pub fn available_tokens(&self) -> f64 {
        self.tokens
    }

    fn refill(&mut self, now_ms: u64) {
        if now_ms > self.last_update_ms {
            let elapsed_secs = (now_ms - self.last_update_ms) as f64 / 1000.0;
            self.tokens = (self.tokens + elapsed_secs * self.refill_per_sec).min(self.capacity);
            self.last_update_ms = now_ms;
        }
        // Часы «назад» не пополняют корзину и не сдвигают last_update_ms.
    }

    /// Попытаться списать `amount` единиц. Возвращает `true`, если хватило.
    pub fn try_acquire(&mut self, now_ms: u64, amount: u64) -> bool {
        if amount == 0 {
            return true;
        }
        if (amount as f64) > self.capacity {
            // Запрос больше корзины не удовлетворить никогда.
            self.refill(now_ms);
            return false;
        }
        self.refill(now_ms);
        let need = amount as f64;
        if self.tokens + f64::EPSILON >= need {
            self.tokens = (self.tokens - need).max(0.0);
            true
        } else {
            false
        }
    }

    /// Сколько миллисекунд до появления `amount` токенов (`None`, если запрос
    /// больше корзины).
    pub fn time_until_available_ms(&self, now_ms: u64, amount: u64) -> Option<u64> {
        if amount == 0 {
            return Some(0);
        }
        if (amount as f64) > self.capacity {
            return None;
        }
        let mut tokens = self.tokens;
        if now_ms > self.last_update_ms {
            let elapsed = (now_ms - self.last_update_ms) as f64 / 1000.0;
            tokens = (tokens + elapsed * self.refill_per_sec).min(self.capacity);
        }
        let need = amount as f64;
        if tokens >= need {
            return Some(0);
        }
        let missing = need - tokens;
        let secs = missing / self.refill_per_sec;
        Some((secs * 1000.0).ceil() as u64)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn invalid_config() {
        assert!(TokenBucket::new(0, 100).is_err());
        assert!(TokenBucket::new(100, 0).is_err());
        assert!(TokenBucket::new(1, 1).is_ok());
    }

    #[test]
    fn burst_then_deplete_then_refill() {
        let mut bucket = TokenBucket::new(1_000, 5_000).unwrap();
        assert_eq!(bucket.capacity(), 5_000);
        assert!(bucket.try_acquire(1_000, 5_000));
        assert!(!bucket.try_acquire(1_000, 1));
        // 500 мс → 500 токенов.
        assert!(!bucket.try_acquire(1_500, 501));
        assert!(bucket.try_acquire(1_500, 500));
        assert!(!bucket.try_acquire(1_500, 1));
        // 1 с → 1000 токенов, но не больше capacity.
        assert!(bucket.try_acquire(2_500, 1_000));
        assert!(!bucket.try_acquire(2_500, 1));
        assert!(bucket.try_acquire(1_000_000, 5_000));
        assert!(!bucket.try_acquire(1_000_000, 5_001));
    }

    #[test]
    fn refill_is_capped_at_capacity() {
        let mut bucket = TokenBucket::new(1_000, 2_000).unwrap();
        assert!(bucket.try_acquire(0, 2_000));
        assert!(bucket.try_acquire(1_000_000, 2_000));
        assert!(!bucket.try_acquire(1_000_000, 1));
    }

    #[test]
    fn oversized_request_never_succeeds() {
        let mut bucket = TokenBucket::new(10_000, 1_000).unwrap();
        assert!(!bucket.try_acquire(0, 1_001));
        assert!(!bucket.try_acquire(100_000, 5_000));
        assert_eq!(bucket.time_until_available_ms(0, 1_001), None);
        assert!(bucket.try_acquire(0, 1_000));
    }

    #[test]
    fn time_until_available() {
        let mut bucket = TokenBucket::new(1_000, 1_000).unwrap();
        assert!(bucket.try_acquire(0, 1_000));
        assert_eq!(bucket.time_until_available_ms(0, 500), Some(500));
        assert_eq!(bucket.time_until_available_ms(250, 500), Some(250));
        assert_eq!(bucket.time_until_available_ms(500, 0), Some(0));
        assert_eq!(bucket.time_until_available_ms(600, 500), Some(0));
    }

    #[test]
    fn clock_going_backwards_is_safe() {
        let mut bucket = TokenBucket::new(1_000, 1_000).unwrap();
        assert!(bucket.try_acquire(10_000, 1_000));
        // Часы «назад» — не пополняем и не паникуем.
        assert!(!bucket.try_acquire(5_000, 1));
        assert!(!bucket.try_acquire(9_999, 1));
        // Возврат к 10_500 → 500 токенов.
        assert!(bucket.try_acquire(10_500, 500));
    }

    #[test]
    fn zero_amount_is_free() {
        let mut bucket = TokenBucket::new(100, 100).unwrap();
        assert!(bucket.try_acquire(0, 0));
        assert!(bucket.try_acquire(0, 100));
        assert!(bucket.try_acquire(0, 0));
    }
}
