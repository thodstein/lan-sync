//! Энергопрофили «Дом / Работа / Поездка».

use crate::battery::{BatteryGuard, BATTERY_FORCE_HIBERNATE_BELOW};
use crate::policy::{PowerPolicy, TargetPowerState};
use crate::schedule::{MAX_ACTIVE_DURATION_MINUTES, MIN_ACTIVE_DURATION_MINUTES};
use crate::PowerError;

/// Энергопрофиль.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EnergyProfile {
    Home,
    Work,
    Trip,
}

impl EnergyProfile {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::Home => "home",
            Self::Work => "work",
            Self::Trip => "trip",
        }
    }

    pub fn all() -> [EnergyProfile; 3] {
        [Self::Home, Self::Work, Self::Trip]
    }
}

/// Параметры энергопрофиля.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EnergyProfileConfig {
    pub profile: EnergyProfile,
    pub default_policy: PowerPolicy,
    pub max_active_duration_minutes: u16,
    pub allow_wake_on_lan: bool,
    pub battery_guard: BatteryGuard,
    pub default_target_state: TargetPowerState,
    pub display_sleep_after_minutes: u16,
    /// Дополнительный запас прочности для grace пустой очереди (минуты).
    pub idle_grace_minutes: i64,
}

impl EnergyProfileConfig {
    /// Значения профиля по умолчанию.
    ///
    /// * Дом: `SMART_SYNC_WITH_CAP`, потолок 16 ч, WoL разрешён, цель S4.
    /// * Работа: `FIXED_WINDOW`, потолок 8 ч, WoL разрешён, цель S4.
    /// * Поездка: `SMART_SYNC_WITH_CAP`, потолок 3 ч, WoL запрещён, цель
    ///   Sleep S0-S3 (ноутбук в дороге), дисплей гаснет быстрее.
    pub fn for_profile(profile: EnergyProfile) -> Self {
        let battery_guard =
            BatteryGuard::new(BATTERY_FORCE_HIBERNATE_BELOW).expect("порог 20 валиден");
        match profile {
            EnergyProfile::Home => Self {
                profile,
                default_policy: PowerPolicy::SmartSyncWithCap,
                max_active_duration_minutes: MAX_ACTIVE_DURATION_MINUTES,
                allow_wake_on_lan: true,
                battery_guard,
                default_target_state: TargetPowerState::HibernateS4,
                display_sleep_after_minutes: 10,
                idle_grace_minutes: crate::policy::SMART_SYNC_EMPTY_GRACE_MINUTES,
            },
            EnergyProfile::Work => Self {
                profile,
                default_policy: PowerPolicy::FixedWindow,
                max_active_duration_minutes: 8 * 60,
                allow_wake_on_lan: true,
                battery_guard,
                default_target_state: TargetPowerState::HibernateS4,
                display_sleep_after_minutes: 15,
                idle_grace_minutes: crate::policy::SMART_SYNC_EMPTY_GRACE_MINUTES,
            },
            EnergyProfile::Trip => Self {
                profile,
                default_policy: PowerPolicy::SmartSyncWithCap,
                max_active_duration_minutes: 3 * 60,
                allow_wake_on_lan: false,
                battery_guard,
                default_target_state: TargetPowerState::SleepS0S3,
                display_sleep_after_minutes: 5,
                idle_grace_minutes: crate::policy::SMART_SYNC_EMPTY_GRACE_MINUTES,
            },
        }
    }

    /// Проверить инварианты профиля.
    pub fn validate(&self) -> Result<(), PowerError> {
        if !(MIN_ACTIVE_DURATION_MINUTES..=MAX_ACTIVE_DURATION_MINUTES)
            .contains(&self.max_active_duration_minutes)
        {
            return Err(PowerError::InvalidDuration(
                self.max_active_duration_minutes,
            ));
        }
        if self.display_sleep_after_minutes == 0 {
            return Err(PowerError::InvalidSchedule(
                "display_sleep_after_minutes должен быть > 0".into(),
            ));
        }
        if self.idle_grace_minutes < 0 {
            return Err(PowerError::InvalidSchedule(
                "idle_grace_minutes не может быть отрицательным".into(),
            ));
        }
        Ok(())
    }

    /// Ограничить запрошенную длительность потолком профиля (5..=960).
    pub fn clamp_duration(&self, requested_minutes: u16) -> Result<u16, PowerError> {
        let clamped = requested_minutes.min(self.max_active_duration_minutes);
        if clamped < MIN_ACTIVE_DURATION_MINUTES {
            return Err(PowerError::InvalidDuration(requested_minutes));
        }
        Ok(clamped)
    }

    /// Разрешён ли облачный Telegram-канал/пробуждение по WoL в этом профиле.
    pub fn cloud_wake_allowed(&self) -> bool {
        self.allow_wake_on_lan
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn profiles_have_distinct_defaults() {
        let home = EnergyProfileConfig::for_profile(EnergyProfile::Home);
        let work = EnergyProfileConfig::for_profile(EnergyProfile::Work);
        let trip = EnergyProfileConfig::for_profile(EnergyProfile::Trip);

        assert_eq!(home.profile.as_str(), "home");
        assert_eq!(home.default_policy, PowerPolicy::SmartSyncWithCap);
        assert_eq!(home.max_active_duration_minutes, 960);
        assert!(home.allow_wake_on_lan);
        assert_eq!(home.default_target_state, TargetPowerState::HibernateS4);

        assert_eq!(work.default_policy, PowerPolicy::FixedWindow);
        assert_eq!(work.max_active_duration_minutes, 480);
        assert!(work.allow_wake_on_lan);
        assert_eq!(work.battery_guard.threshold_percent(), 20);

        assert_eq!(trip.default_policy, PowerPolicy::SmartSyncWithCap);
        assert_eq!(trip.max_active_duration_minutes, 180);
        assert!(!trip.allow_wake_on_lan);
        assert!(!trip.cloud_wake_allowed());
        assert_eq!(trip.default_target_state, TargetPowerState::SleepS0S3);
        assert!(trip.display_sleep_after_minutes < home.display_sleep_after_minutes);

        for p in EnergyProfile::all() {
            let cfg = EnergyProfileConfig::for_profile(p);
            assert!(cfg.validate().is_ok());
            assert_eq!(
                cfg.battery_guard.evaluate(19, false).unwrap(),
                crate::battery::BatteryAction::FreezeAndForceHibernateS4
            );
        }
        assert_eq!(EnergyProfile::all().len(), 3);
    }

    #[test]
    fn clamp_duration_applies_profile_cap() {
        let trip = EnergyProfileConfig::for_profile(EnergyProfile::Trip);
        assert_eq!(trip.clamp_duration(600).unwrap(), 180);
        assert_eq!(trip.clamp_duration(90).unwrap(), 90);
        assert_eq!(trip.clamp_duration(5).unwrap(), 5);
        assert!(trip.clamp_duration(4).is_err());
    }

    #[test]
    fn validation_rejects_bad_config() {
        let mut cfg = EnergyProfileConfig::for_profile(EnergyProfile::Home);
        cfg.max_active_duration_minutes = 4;
        assert!(cfg.validate().is_err());
        let mut cfg = EnergyProfileConfig::for_profile(EnergyProfile::Home);
        cfg.display_sleep_after_minutes = 0;
        assert!(cfg.validate().is_err());
        let mut cfg = EnergyProfileConfig::for_profile(EnergyProfile::Home);
        cfg.idle_grace_minutes = -1;
        assert!(cfg.validate().is_err());
    }
}
