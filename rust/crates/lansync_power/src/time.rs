//! Гражданское время (UTC, без внешних зависимостей) и календарная
//! арифметика: минуты от Unix epoch, день недели, високосные годы.

use crate::PowerError;

/// Дата и время с точностью до минуты (UTC).
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord)]
pub struct CivilTime {
    pub year: i32,
    pub month: u8,
    pub day: u8,
    pub hour: u8,
    pub minute: u8,
}

pub(crate) fn is_leap_year(year: i32) -> bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

pub(crate) fn days_in_month(year: i32, month: u8) -> u8 {
    match month {
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        4 | 6 | 9 | 11 => 30,
        2 => {
            if is_leap_year(year) {
                29
            } else {
                28
            }
        }
        _ => 0,
    }
}

/// Дни от 1970-01-01 (алгоритм Howard Hinnant).
pub(crate) fn days_from_civil(year: i32, month: u8, day: u8) -> i64 {
    let y = i64::from(year) - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = (y - era * 400) as u64; // [0, 399]
    let m = u64::from(month);
    let d = u64::from(day);
    let doy = (153 * (if m > 2 { m - 3 } else { m + 9 }) + 2) / 5 + d - 1; // [0, 365]
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy; // [0, 146096]
    era * 146_097 + doe as i64 - 719_468
}

/// Обратное преобразование дней от 1970-01-01 в (год, месяц, день).
pub(crate) fn civil_from_days(days: i64) -> (i32, u8, u8) {
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = (z - era * 146_097) as u64; // [0, 146096]
    let yoe = (doe - doe / 1460 + doe / 36524 - doe / 146_096) / 365; // [0, 399]
    let y = yoe as i64 + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100); // [0, 365]
    let mp = (5 * doy + 2) / 153; // [0, 11]
    let d = doy - (153 * mp + 2) / 5 + 1; // [1, 31]
    let m = if mp < 10 { mp + 3 } else { mp - 9 }; // [1, 12]
    ((y + if m <= 2 { 1 } else { 0 }) as i32, m as u8, d as u8)
}

impl CivilTime {
    /// Валидировать и создать время (год 1970..=9999).
    pub fn new(year: i32, month: u8, day: u8, hour: u8, minute: u8) -> Result<Self, PowerError> {
        let t = Self {
            year,
            month,
            day,
            hour,
            minute,
        };
        t.validate()?;
        Ok(t)
    }

    pub fn validate(&self) -> Result<(), PowerError> {
        if !(1970..=9999).contains(&self.year) {
            return Err(PowerError::InvalidCivilTime(format!(
                "год {} вне 1970..=9999",
                self.year
            )));
        }
        if !(1..=12).contains(&self.month) {
            return Err(PowerError::InvalidCivilTime(format!(
                "месяц {} вне 1..=12",
                self.month
            )));
        }
        let max_day = days_in_month(self.year, self.month);
        if self.day == 0 || self.day > max_day {
            return Err(PowerError::InvalidCivilTime(format!(
                "день {} недопустим для {:04}-{:02}",
                self.day, self.year, self.month
            )));
        }
        if self.hour > 23 || self.minute > 59 {
            return Err(PowerError::InvalidCivilTime(format!(
                "время {:02}:{:02} недопустимо",
                self.hour, self.minute
            )));
        }
        Ok(())
    }

    /// Минуты от 1970-01-01T00:00 UTC.
    pub fn to_unix_minutes(&self) -> i64 {
        days_from_civil(self.year, self.month, self.day) * 1440
            + i64::from(self.hour) * 60
            + i64::from(self.minute)
    }

    /// Построить из минут от Unix epoch (диапазон 1970..=9999).
    pub fn from_unix_minutes(minutes: i64) -> Result<Self, PowerError> {
        let days = minutes.div_euclid(1440);
        let rem = minutes.rem_euclid(1440) as u32;
        let (year, month, day) = civil_from_days(days);
        let t = Self {
            year,
            month,
            day,
            hour: (rem / 60) as u8,
            minute: (rem % 60) as u8,
        };
        t.validate()?;
        Ok(t)
    }

    /// День недели: 0 = воскресенье, 1 = понедельник, …, 6 = суббота.
    pub fn weekday(&self) -> u8 {
        let days = days_from_civil(self.year, self.month, self.day);
        // 1970-01-01 — четверг (4 при Sunday=0).
        (days + 4).rem_euclid(7) as u8
    }

    /// Добавить минуты с проверкой диапазона.
    pub fn add_minutes(&self, minutes: i64) -> Result<Self, PowerError> {
        let total = self
            .to_unix_minutes()
            .checked_add(minutes)
            .ok_or_else(|| PowerError::InvalidCivilTime("переполнение времени".into()))?;
        Self::from_unix_minutes(total)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn epoch_and_known_dates() {
        let epoch = CivilTime::from_unix_minutes(0).unwrap();
        assert_eq!(
            epoch,
            CivilTime {
                year: 1970,
                month: 1,
                day: 1,
                hour: 0,
                minute: 0
            }
        );
        assert_eq!(epoch.weekday(), 4); // четверг
        assert_eq!(epoch.to_unix_minutes(), 0);

        // 2026-12-30 — среда (3).
        let d = CivilTime::new(2026, 12, 30, 12, 34).unwrap();
        assert_eq!(d.weekday(), 3);
        let m = d.to_unix_minutes();
        assert_eq!(CivilTime::from_unix_minutes(m).unwrap(), d);
    }

    #[test]
    fn roundtrip_across_many_days() {
        let start = CivilTime::new(2024, 2, 27, 23, 59)
            .unwrap()
            .to_unix_minutes();
        for offset in 0..=(5 * 1440) {
            let t = CivilTime::from_unix_minutes(start + offset).unwrap();
            assert_eq!(t.to_unix_minutes(), start + offset);
        }
        // 2024-02-29 существует, 2023-02-29 — нет.
        assert!(CivilTime::new(2024, 2, 29, 0, 0).is_ok());
        assert!(CivilTime::new(2023, 2, 29, 0, 0).is_err());
        assert!(CivilTime::new(2026, 4, 31, 0, 0).is_err());
        assert!(CivilTime::new(2026, 1, 1, 24, 0).is_err());
        assert!(CivilTime::new(2026, 1, 1, 0, 60).is_err());
        assert!(CivilTime::new(1969, 12, 31, 23, 59).is_err());
        assert!(CivilTime::new(10000, 1, 1, 0, 0).is_err());
    }

    #[test]
    fn add_minutes_handles_day_and_year_boundaries() {
        let t = CivilTime::new(2026, 12, 31, 23, 30).unwrap();
        let next = t.add_minutes(45).unwrap();
        assert_eq!(next, CivilTime::new(2027, 1, 1, 0, 15).unwrap());
        let leap = CivilTime::new(2024, 2, 28, 23, 0)
            .unwrap()
            .add_minutes(24 * 60)
            .unwrap();
        assert_eq!((leap.month, leap.day), (2, 29));
        assert!(t.add_minutes(i64::MAX).is_err());
    }
}
