//! `BatteryGuard`: при разряде ниже 20% (без зарядки) — заморозка задач и
//! принудительная гибернация S4.

use crate::PowerError;

/// Порог принудительной гибернации: строго ниже 20%.
pub const BATTERY_FORCE_HIBERNATE_BELOW: u8 = 20;

/// Реакция на состояние батареи.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BatteryAction {
    /// Всё в порядке (зарядка или заряд >= порога).
    Normal,
    /// Заморозить очереди/задачи и принудительно уйти в S4.
    FreezeAndForceHibernateS4,
}

/// Guard батареи с настраиваемым порогом (по умолчанию 20%).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct BatteryGuard {
    threshold_percent: u8,
}

impl Default for BatteryGuard {
    fn default() -> Self {
        Self::new(BATTERY_FORCE_HIBERNATE_BELOW).expect("порог 20 валиден")
    }
}

impl BatteryGuard {
    /// Создать guard с порогом 1..=100%.
    pub fn new(threshold_percent: u8) -> Result<Self, PowerError> {
        if threshold_percent == 0 || threshold_percent > 100 {
            return Err(PowerError::InvalidBatteryThreshold(threshold_percent));
        }
        Ok(Self { threshold_percent })
    }

    pub fn threshold_percent(&self) -> u8 {
        self.threshold_percent
    }

    /// Оценить заряд (`percent` 0..=100) и флаг зарядки.
    pub fn evaluate(&self, percent: u8, charging: bool) -> Result<BatteryAction, PowerError> {
        if percent > 100 {
            return Err(PowerError::InvalidBatteryPercent(percent));
        }
        if !charging && percent < self.threshold_percent {
            Ok(BatteryAction::FreezeAndForceHibernateS4)
        } else {
            Ok(BatteryAction::Normal)
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn below_20_percent_on_battery_freezes_and_hibernates() {
        let guard = BatteryGuard::default();
        assert_eq!(guard.threshold_percent(), 20);
        assert_eq!(
            guard.evaluate(19, false).unwrap(),
            BatteryAction::FreezeAndForceHibernateS4
        );
        assert_eq!(
            guard.evaluate(0, false).unwrap(),
            BatteryAction::FreezeAndForceHibernateS4
        );
        assert_eq!(
            guard.evaluate(1, false).unwrap(),
            BatteryAction::FreezeAndForceHibernateS4
        );
    }

    #[test]
    fn boundary_20_is_normal_and_charging_overrides() {
        let guard = BatteryGuard::default();
        assert_eq!(guard.evaluate(20, false).unwrap(), BatteryAction::Normal);
        assert_eq!(guard.evaluate(100, false).unwrap(), BatteryAction::Normal);
        assert_eq!(guard.evaluate(5, true).unwrap(), BatteryAction::Normal);
        assert_eq!(guard.evaluate(0, true).unwrap(), BatteryAction::Normal);
    }

    #[test]
    fn custom_threshold_and_validation() {
        let guard = BatteryGuard::new(35).unwrap();
        assert_eq!(
            guard.evaluate(34, false).unwrap(),
            BatteryAction::FreezeAndForceHibernateS4
        );
        assert_eq!(guard.evaluate(35, false).unwrap(), BatteryAction::Normal);
        assert!(BatteryGuard::new(0).is_err());
        assert!(BatteryGuard::new(101).is_err());
        assert!(matches!(
            guard.evaluate(101, false),
            Err(PowerError::InvalidBatteryPercent(101))
        ));
    }
}
