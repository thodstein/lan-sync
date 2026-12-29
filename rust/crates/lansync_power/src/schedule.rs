//! Модели расписаний (cron / интервал / разовое окно) и их валидация.

use crate::cron::CronSchedule;
use crate::policy::TargetPowerState;
use crate::time::CivilTime;
use crate::PowerError;

/// Минимальная длительность активного окна: 5 минут.
pub const MIN_ACTIVE_DURATION_MINUTES: u16 = 5;
/// Максимальная длительность активного окна: 16 часов.
pub const MAX_ACTIVE_DURATION_MINUTES: u16 = 16 * 60;
/// Минимальный интервал повторения: 1 минута.
pub const MIN_INTERVAL_MINUTES: u32 = 1;
/// Максимальный интервал повторения: 7 суток.
pub const MAX_INTERVAL_MINUTES: u32 = 7 * 24 * 60;

/// Вид расписания.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ScheduleKind {
    Cron(CronSchedule),
    /// Повтор каждые `every_minutes` начиная от `anchor`.
    Interval {
        every_minutes: u32,
        anchor: CivilTime,
    },
    /// Однократное срабатывание в указанное время (UTC).
    OneTime(CivilTime),
}

impl ScheduleKind {
    pub fn cron(expr: &str) -> Result<Self, PowerError> {
        Ok(Self::Cron(CronSchedule::parse(expr)?))
    }

    pub fn interval(every_minutes: u32, anchor: CivilTime) -> Result<Self, PowerError> {
        if !(MIN_INTERVAL_MINUTES..=MAX_INTERVAL_MINUTES).contains(&every_minutes) {
            return Err(PowerError::InvalidInterval(every_minutes));
        }
        anchor.validate()?;
        Ok(Self::Interval {
            every_minutes,
            anchor,
        })
    }

    pub fn one_time(at: CivilTime) -> Result<Self, PowerError> {
        at.validate()?;
        Ok(Self::OneTime(at))
    }

    /// Проверка параметров (для `Interval`/`OneTime`, собранных вручную).
    pub fn validate(&self) -> Result<(), PowerError> {
        match self {
            Self::Cron(_) => Ok(()),
            Self::Interval {
                every_minutes,
                anchor,
            } => {
                if !(MIN_INTERVAL_MINUTES..=MAX_INTERVAL_MINUTES).contains(every_minutes) {
                    return Err(PowerError::InvalidInterval(*every_minutes));
                }
                anchor.validate()
            }
            Self::OneTime(at) => at.validate(),
        }
    }

    /// Следующий запуск строго после `after` (или `None`, если его не будет).
    pub fn next_after(&self, after: &CivilTime) -> Option<CivilTime> {
        after.validate().ok()?;
        match self {
            Self::Cron(cron) => cron.next_after(after),
            Self::Interval {
                every_minutes,
                anchor,
            } => {
                if *every_minutes == 0 {
                    return None;
                }
                let after_m = after.to_unix_minutes();
                let anchor_m = anchor.to_unix_minutes();
                let every = i64::from(*every_minutes);
                let next_m = if after_m < anchor_m {
                    anchor_m
                } else {
                    let diff = after_m - anchor_m;
                    let k = diff / every + 1;
                    anchor_m.checked_add(k.checked_mul(every)?)?
                };
                CivilTime::from_unix_minutes(next_m).ok()
            }
            Self::OneTime(at) => {
                if at.to_unix_minutes() > after.to_unix_minutes() {
                    Some(*at)
                } else {
                    None
                }
            }
        }
    }
}

/// Политика поведения сессии питания.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PowerPolicy {
    /// Grace 3 мин при пустой очереди, активный трафик продлевает до потолка.
    SmartSyncWithCap,
    /// Строгое окно `active_duration_minutes` независимо от очереди.
    FixedWindow,
    /// Не выключать по расписанию (только ручная отмена/батарея).
    StayAwake,
}

impl PowerPolicy {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::SmartSyncWithCap => "SMART_SYNC_WITH_CAP",
            Self::FixedWindow => "FIXED_WINDOW",
            Self::StayAwake => "STAY_AWAKE",
        }
    }
}

/// Расписание питания с валидированной длительностью и политикой.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PowerSchedule {
    pub id: String,
    pub kind: ScheduleKind,
    pub active_duration_minutes: u16,
    pub policy: PowerPolicy,
    pub target_state: TargetPowerState,
    pub enabled: bool,
}

impl PowerSchedule {
    pub fn new(
        id: impl Into<String>,
        kind: ScheduleKind,
        active_duration_minutes: u16,
        policy: PowerPolicy,
        target_state: TargetPowerState,
    ) -> Result<Self, PowerError> {
        let schedule = Self {
            id: id.into(),
            kind,
            active_duration_minutes,
            policy,
            target_state,
            enabled: true,
        };
        schedule.validate()?;
        Ok(schedule)
    }

    /// Валидация всех полей (включая собранные вручную структуры).
    pub fn validate(&self) -> Result<(), PowerError> {
        if self.id.trim().is_empty() {
            return Err(PowerError::InvalidSchedule(
                "id расписания не может быть пустым".into(),
            ));
        }
        if !(MIN_ACTIVE_DURATION_MINUTES..=MAX_ACTIVE_DURATION_MINUTES)
            .contains(&self.active_duration_minutes)
        {
            return Err(PowerError::InvalidDuration(self.active_duration_minutes));
        }
        self.kind.validate()
    }

    /// Следующий запуск; выключенные расписания не срабатывают.
    pub fn next_trigger(&self, after: &CivilTime) -> Option<CivilTime> {
        if !self.enabled {
            return None;
        }
        self.kind.next_after(after)
    }

    /// Момент окончания активного окна для запуска в `trigger`.
    pub fn window_end(&self, trigger: &CivilTime) -> Option<CivilTime> {
        trigger
            .add_minutes(i64::from(self.active_duration_minutes))
            .ok()
    }

    /// Валидировать длительность активного окна (5 мин – 16 ч).
    pub fn validate_duration(duration: u16) -> Result<u16, PowerError> {
        if (MIN_ACTIVE_DURATION_MINUTES..=MAX_ACTIVE_DURATION_MINUTES).contains(&duration) {
            Ok(duration)
        } else {
            Err(PowerError::InvalidDuration(duration))
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ct(y: i32, mo: u8, d: u8, h: u8, mi: u8) -> CivilTime {
        CivilTime::new(y, mo, d, h, mi).unwrap()
    }

    #[test]
    fn duration_bounds_5_min_to_16_hours() {
        assert!(PowerSchedule::validate_duration(5).is_ok());
        assert!(PowerSchedule::validate_duration(960).is_ok());
        assert_eq!(
            PowerSchedule::validate_duration(4),
            Err(PowerError::InvalidDuration(4))
        );
        assert_eq!(
            PowerSchedule::validate_duration(961),
            Err(PowerError::InvalidDuration(961))
        );
        assert!(PowerSchedule::validate_duration(0).is_err());

        let kind = ScheduleKind::cron("0 9 * * *").unwrap();
        assert!(PowerSchedule::new(
            "night",
            kind.clone(),
            4,
            PowerPolicy::FixedWindow,
            TargetPowerState::HibernateS4
        )
        .is_err());
        assert!(PowerSchedule::new(
            "night",
            kind,
            960,
            PowerPolicy::FixedWindow,
            TargetPowerState::HibernateS4
        )
        .is_ok());
    }

    #[test]
    fn schedule_validation_fields() {
        let kind = ScheduleKind::cron("0 9 * * *").unwrap();
        assert!(PowerSchedule::new(
            "  ",
            kind.clone(),
            60,
            PowerPolicy::StayAwake,
            TargetPowerState::SleepS0S3
        )
        .is_err());

        let bad_interval = ScheduleKind::Interval {
            every_minutes: 0,
            anchor: ct(2026, 1, 1, 0, 0),
        };
        assert!(PowerSchedule::new(
            "i",
            bad_interval,
            60,
            PowerPolicy::StayAwake,
            TargetPowerState::HibernateS4
        )
        .is_err());

        let bad_anchor = ScheduleKind::Interval {
            every_minutes: 30,
            anchor: CivilTime {
                year: 2026,
                month: 2,
                day: 30,
                hour: 0,
                minute: 0,
            },
        };
        assert!(PowerSchedule::new(
            "i",
            bad_anchor,
            60,
            PowerPolicy::StayAwake,
            TargetPowerState::HibernateS4
        )
        .is_err());

        assert!(ScheduleKind::interval(0, ct(2026, 1, 1, 0, 0)).is_err());
        assert!(ScheduleKind::interval(MAX_INTERVAL_MINUTES + 1, ct(2026, 1, 1, 0, 0)).is_err());
        assert!(ScheduleKind::interval(MAX_INTERVAL_MINUTES, ct(2026, 1, 1, 0, 0)).is_ok());
    }

    #[test]
    fn interval_schedule_next_trigger() {
        let start = ct(2026, 1, 1, 8, 0);
        let kind = ScheduleKind::interval(45, start).unwrap();
        assert_eq!(kind.next_after(&ct(2026, 1, 1, 7, 0)).unwrap(), start);
        assert_eq!(kind.next_after(&start).unwrap(), ct(2026, 1, 1, 8, 45));
        assert_eq!(
            kind.next_after(&ct(2026, 1, 1, 8, 45)).unwrap(),
            ct(2026, 1, 1, 9, 30)
        );
        assert_eq!(
            kind.next_after(&ct(2026, 1, 1, 8, 46)).unwrap(),
            ct(2026, 1, 1, 9, 30)
        );
    }

    #[test]
    fn one_time_schedule_and_disabled() {
        let at = ct(2026, 12, 31, 23, 0);
        let mut schedule = PowerSchedule::new(
            "newyear",
            ScheduleKind::one_time(at).unwrap(),
            30,
            PowerPolicy::SmartSyncWithCap,
            TargetPowerState::HibernateS4,
        )
        .unwrap();
        assert_eq!(schedule.next_trigger(&ct(2026, 12, 31, 22, 0)), Some(at));
        assert_eq!(schedule.next_trigger(&at), None);
        assert_eq!(schedule.next_trigger(&ct(2027, 1, 1, 0, 0)), None);

        schedule.enabled = false;
        assert_eq!(schedule.next_trigger(&ct(2026, 12, 31, 22, 0)), None);
    }

    #[test]
    fn window_end_and_cron_trigger() {
        let schedule = PowerSchedule::new(
            "morning",
            ScheduleKind::cron("0 9 * * 1-5").unwrap(),
            120,
            PowerPolicy::SmartSyncWithCap,
            TargetPowerState::HibernateS4,
        )
        .unwrap();
        // 2026-12-30 — среда.
        let trigger = schedule.next_trigger(&ct(2026, 12, 30, 8, 0)).unwrap();
        assert_eq!(trigger, ct(2026, 12, 30, 9, 0));
        assert_eq!(
            schedule.window_end(&trigger).unwrap(),
            ct(2026, 12, 30, 11, 0)
        );
        // Пятница 2027-01-01 09:00 — ещё срабатывание; после 10:00 следующий
        // запуск в понедельник 2027-01-04.
        assert_eq!(
            schedule.next_trigger(&ct(2027, 1, 1, 8, 0)).unwrap(),
            ct(2027, 1, 1, 9, 0)
        );
        let next = schedule.next_trigger(&ct(2027, 1, 1, 10, 0)).unwrap();
        assert_eq!(next, ct(2027, 1, 4, 9, 0));
    }

    #[test]
    fn policy_names() {
        assert_eq!(
            PowerPolicy::SmartSyncWithCap.as_str(),
            "SMART_SYNC_WITH_CAP"
        );
        assert_eq!(PowerPolicy::FixedWindow.as_str(), "FIXED_WINDOW");
        assert_eq!(PowerPolicy::StayAwake.as_str(), "STAY_AWAKE");
    }
}
