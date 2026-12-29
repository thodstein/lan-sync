//! Cron-расписание из 5 полей: `минута час день_месяца месяц день_недели`.
//!
//! Поддерживаются `*`, списки `,`, диапазоны `a-b`, шаги `/n`
//! (`*/5`, `1-10/2`, `5/15`). День недели: 0 = воскресенье … 6 = суббота,
//! 7 — псевдоним воскресенья. При одновременном ограничении day-of-month и
//! day-of-week действует классическое OR-правило Vixie cron.

use crate::time::CivilTime;
use crate::PowerError;

/// Маска «любой день недели» (биты 0..=6).
pub const CRON_DOW_ANY_MASK: u8 = 0x7F;

/// Разобранное cron-расписание.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CronSchedule {
    minutes: u64,
    hours: u32,
    days_of_month: u32,
    months: u16,
    days_of_week: u8,
    dom_unrestricted: bool,
    dow_unrestricted: bool,
}

struct FieldSpec {
    name: &'static str,
    min: u32,
    max: u32,
}

fn parse_field(
    raw: &str,
    spec: &FieldSpec,
    normalize: fn(u32) -> u32,
) -> Result<(u64, bool), PowerError> {
    let field = raw.trim();
    if field.is_empty() {
        return Err(PowerError::InvalidCronField {
            field: spec.name,
            reason: "пустое поле".into(),
        });
    }
    let unrestricted = field.starts_with('*');
    let mut mask: u64 = 0;
    for part in field.split(',') {
        if part.is_empty() {
            return Err(PowerError::InvalidCronField {
                field: spec.name,
                reason: "пустой элемент списка".into(),
            });
        }
        let (range_part, step) = match part.split_once('/') {
            Some((range, step_str)) => {
                if step_str.is_empty() || step_str.contains('/') {
                    return Err(PowerError::InvalidCronField {
                        field: spec.name,
                        reason: format!("некорректный шаг «{part}»"),
                    });
                }
                let step: u32 = step_str.parse().map_err(|_| PowerError::InvalidCronField {
                    field: spec.name,
                    reason: format!("нечисловой шаг «{step_str}»"),
                })?;
                if step == 0 {
                    return Err(PowerError::InvalidCronField {
                        field: spec.name,
                        reason: "шаг не может быть 0".into(),
                    });
                }
                (range, Some(step))
            }
            None => (part, None),
        };
        let (start, end) = if range_part == "*" {
            (spec.min, spec.max)
        } else if let Some((a, b)) = range_part.split_once('-') {
            if a.is_empty() || b.is_empty() || b.contains('-') {
                return Err(PowerError::InvalidCronField {
                    field: spec.name,
                    reason: format!("некорректный диапазон «{range_part}»"),
                });
            }
            let a: u32 = a.parse().map_err(|_| PowerError::InvalidCronField {
                field: spec.name,
                reason: format!("нечисловое начало «{a}»"),
            })?;
            let b: u32 = b.parse().map_err(|_| PowerError::InvalidCronField {
                field: spec.name,
                reason: format!("нечисловой конец «{b}»"),
            })?;
            if a > b {
                return Err(PowerError::InvalidCronField {
                    field: spec.name,
                    reason: format!("диапазон {a}-{b} перевёрнут"),
                });
            }
            (a, b)
        } else {
            let value: u32 = range_part
                .parse()
                .map_err(|_| PowerError::InvalidCronField {
                    field: spec.name,
                    reason: format!("нечисловое значение «{range_part}»"),
                })?;
            if step.is_some() {
                // `5/15` = начиная с 5 до максимума с шагом 15.
                (value, spec.max)
            } else {
                (value, value)
            }
        };
        // Для day-of-week допускаем 7 как воскресенье (max = 7 в спецификации).
        if start < spec.min || end > spec.max {
            return Err(PowerError::InvalidCronField {
                field: spec.name,
                reason: format!("значение вне диапазона {}-{}", spec.min, spec.max),
            });
        }
        let step = step.unwrap_or(1) as u64;
        let mut v = start;
        while v <= end {
            let normalized = normalize(v);
            if normalized as usize >= 64 {
                return Err(PowerError::InvalidCronField {
                    field: spec.name,
                    reason: "значение не помещается в маску".into(),
                });
            }
            mask |= 1u64 << normalized;
            match v.checked_add(step as u32) {
                Some(next) => v = next,
                None => break,
            }
        }
    }
    Ok((mask, unrestricted))
}

impl CronSchedule {
    /// Разобрать 5-польное cron-выражение.
    pub fn parse(expr: &str) -> Result<Self, PowerError> {
        let fields: Vec<&str> = expr.split_whitespace().collect();
        if fields.len() != 5 {
            return Err(PowerError::InvalidCron(format!(
                "ожидалось 5 полей, получено {}",
                fields.len()
            )));
        }
        let (minutes, _) = parse_field(
            fields[0],
            &FieldSpec {
                name: "minute",
                min: 0,
                max: 59,
            },
            |v| v,
        )?;
        let (hours, _) = parse_field(
            fields[1],
            &FieldSpec {
                name: "hour",
                min: 0,
                max: 23,
            },
            |v| v,
        )?;
        let (days_of_month, dom_unrestricted) = parse_field(
            fields[2],
            &FieldSpec {
                name: "day-of-month",
                min: 1,
                max: 31,
            },
            |v| v,
        )?;
        let (months, _) = parse_field(
            fields[3],
            &FieldSpec {
                name: "month",
                min: 1,
                max: 12,
            },
            |v| v,
        )?;
        let (days_of_week_raw, dow_unrestricted) = parse_field(
            fields[4],
            &FieldSpec {
                name: "day-of-week",
                min: 0,
                max: 7,
            },
            |v| if v == 7 { 0 } else { v },
        )?;
        Ok(Self {
            minutes,
            hours: hours as u32,
            days_of_month: days_of_month as u32,
            months: months as u16,
            days_of_week: (days_of_week_raw as u8) & CRON_DOW_ANY_MASK,
            dom_unrestricted,
            dow_unrestricted,
        })
    }

    fn matches_minute(&self, minute: u8) -> bool {
        minute < 60 && (self.minutes >> minute) & 1 == 1
    }

    fn matches_hour(&self, hour: u8) -> bool {
        hour < 24 && (self.hours >> hour) & 1 == 1
    }

    fn matches_day(&self, t: &CivilTime) -> bool {
        if self.months & (1 << t.month) == 0 {
            return false;
        }
        let dom_match = t.day >= 1 && (self.days_of_month >> t.day) & 1 == 1;
        let dow_match = (self.days_of_week >> t.weekday()) & 1 == 1;
        match (self.dom_unrestricted, self.dow_unrestricted) {
            (true, true) => true,
            (true, false) => dow_match,
            (false, true) => dom_match,
            (false, false) => dom_match || dow_match,
        }
    }

    /// Совпадает ли время с расписанием.
    pub fn matches(&self, t: &CivilTime) -> bool {
        self.matches_minute(t.minute) && self.matches_hour(t.hour) && self.matches_day(t)
    }

    /// Ближайшее срабатывание строго после `from` (горизонт поиска — 5 лет).
    pub fn next_after(&self, from: &CivilTime) -> Option<CivilTime> {
        let start = from.to_unix_minutes();
        let end = start + 5 * 366 * 1440;
        let first_day = start.div_euclid(1440);
        let last_day = end.div_euclid(1440);
        for day in first_day..=last_day {
            let day_start = day * 1440;
            let day_time = CivilTime::from_unix_minutes(day_start).ok()?;
            if !self.matches_day(&day_time) {
                continue;
            }
            let first_minute = if day_start <= start {
                (start - day_start + 1) as u32
            } else {
                0
            };
            for minute_of_day in first_minute..1440 {
                let hour = (minute_of_day / 60) as u8;
                let minute = (minute_of_day % 60) as u8;
                if self.matches_hour(hour) && self.matches_minute(minute) {
                    return Some(CivilTime {
                        hour,
                        minute,
                        ..day_time
                    });
                }
            }
        }
        None
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ct(y: i32, mo: u8, d: u8, h: u8, mi: u8) -> CivilTime {
        CivilTime::new(y, mo, d, h, mi).unwrap()
    }

    #[test]
    fn parse_basic_and_match() {
        let c = CronSchedule::parse("30 9 * * *").unwrap();
        assert!(c.matches(&ct(2026, 12, 30, 9, 30)));
        assert!(!c.matches(&ct(2026, 12, 30, 9, 31)));
        assert!(!c.matches(&ct(2026, 12, 30, 10, 30)));

        let next = c.next_after(&ct(2026, 12, 30, 9, 30)).unwrap();
        assert_eq!(next, ct(2026, 12, 31, 9, 30));
        let next = c.next_after(&ct(2026, 12, 30, 9, 29)).unwrap();
        assert_eq!(next, ct(2026, 12, 30, 9, 30));
    }

    #[test]
    fn lists_ranges_steps_and_sunday_alias() {
        let c = CronSchedule::parse("*/15 8-10 1,15 * 7").unwrap();
        // 7 = воскресенье; 2026-11-01 — воскресенье.
        assert_eq!(ct(2026, 11, 1, 0, 0).weekday(), 0);
        assert!(c.matches(&ct(2026, 11, 1, 8, 0)));
        assert!(c.matches(&ct(2026, 11, 1, 10, 45)));
        assert!(!c.matches(&ct(2026, 11, 1, 10, 50)));
        assert!(!c.matches(&ct(2026, 11, 1, 11, 0)));
        // 15-е число — тоже срабатывание (OR для dom/dow).
        assert!(c.matches(&ct(2026, 11, 15, 9, 30)));

        let c2 = CronSchedule::parse("5/20 * * * *").unwrap();
        assert!(c2.matches(&ct(2026, 1, 1, 0, 5)));
        assert!(c2.matches(&ct(2026, 1, 1, 0, 25)));
        assert!(c2.matches(&ct(2026, 1, 1, 0, 45)));
        assert!(!c2.matches(&ct(2026, 1, 1, 0, 50)));
        assert!(!c2.matches(&ct(2026, 1, 1, 0, 0)));
    }

    #[test]
    fn dom_dow_or_semantics_and_restricted() {
        // 1-е число ИЛИ понедельник, 09:00.
        let c = CronSchedule::parse("0 9 1 * 1").unwrap();
        // 2026-12-30 — среда, не 1-е.
        assert!(!c.matches(&ct(2026, 12, 30, 9, 0)));
        // 2027-02-01 — понедельник и 1-е.
        assert_eq!(ct(2027, 2, 1, 0, 0).weekday(), 1);
        assert!(c.matches(&ct(2027, 2, 1, 9, 0)));
        // 2027-02-08 — понедельник, не 1-е → срабатывает по dow.
        assert!(c.matches(&ct(2027, 2, 8, 9, 0)));
        // 2027-02-02 — вторник, не 1-е → не срабатывает.
        assert!(!c.matches(&ct(2027, 2, 2, 9, 0)));

        // Если dom = *, работает только dow.
        let only_dow = CronSchedule::parse("0 9 * * 1").unwrap();
        assert!(only_dow.matches(&ct(2027, 2, 8, 9, 0)));
        assert!(only_dow.matches(&ct(2027, 2, 1, 9, 0))); // понедельник
        assert!(!only_dow.matches(&ct(2027, 2, 2, 9, 0))); // вторник
        assert!(!only_dow.matches(&ct(2027, 2, 3, 9, 0)));
    }

    #[test]
    fn next_after_handles_month_year_and_leap_day() {
        let monthly = CronSchedule::parse("0 0 1 * *").unwrap();
        assert_eq!(
            monthly.next_after(&ct(2026, 12, 15, 0, 0)).unwrap(),
            ct(2027, 1, 1, 0, 0)
        );
        let leap = CronSchedule::parse("0 0 29 2 *").unwrap();
        assert_eq!(
            leap.next_after(&ct(2025, 1, 1, 0, 0)).unwrap(),
            ct(2028, 2, 29, 0, 0)
        );
        // Несуществующая дата (30 февраля) никогда не срабатывает.
        let impossible = CronSchedule::parse("0 0 30 2 *").unwrap();
        assert!(impossible.next_after(&ct(2026, 1, 1, 0, 0)).is_none());
        // Воскресный запуск: 2027-01-03 — воскресенье.
        let sun = CronSchedule::parse("0 12 * * 0").unwrap();
        assert_eq!(
            sun.next_after(&ct(2026, 12, 31, 12, 0)).unwrap(),
            ct(2027, 1, 3, 12, 0)
        );
    }

    #[test]
    fn parse_errors() {
        for bad in [
            "",
            "* * * *",
            "* * * * * *",
            "60 * * * *",
            "* 24 * * *",
            "* * 0 * *",
            "* * 32 * *",
            "* * * 0 *",
            "* * * 13 *",
            "* * * * 8",
            "*/0 * * * *",
            "5-2 * * * *",
            "1-2-3 * * * *",
            "abc * * * *",
            "1,,2 * * * *",
            "*/ * * * *",
            "1/2/3 * * * *",
        ] {
            assert!(
                CronSchedule::parse(bad).is_err(),
                "должно отклоняться: {bad:?}"
            );
        }
        // 7 как воскресенье допустим.
        assert!(CronSchedule::parse("0 0 * * 7").is_ok());
        assert!(CronSchedule::parse("0 0 31 12 *").is_ok());
    }
}
