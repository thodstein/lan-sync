//! Trip Guard / телеметрия / горячие папки: пороги CPU/GPU/температур/
//! памяти/места/батареи/зависших процессов, тревога при несанкционированном
//! включении/разблокировке, hot folder события.

use std::path::{Component, PathBuf};

use crate::ProError;

/// Пороги телеметрии.
#[derive(Debug, Clone, PartialEq)]
pub struct Thresholds {
    pub cpu_temp_c: f32,
    pub gpu_temp_c: f32,
    pub cpu_load_percent: f32,
    pub memory_used_percent: f32,
    pub min_disk_free_percent: f32,
    pub min_battery_percent: u8,
    pub hung_process_secs: u64,
}

impl Default for Thresholds {
    fn default() -> Self {
        Self {
            cpu_temp_c: 90.0,
            gpu_temp_c: 85.0,
            cpu_load_percent: 95.0,
            memory_used_percent: 92.0,
            min_disk_free_percent: 10.0,
            min_battery_percent: 20,
            hung_process_secs: 30,
        }
    }
}

impl Thresholds {
    fn validate(&self) -> Result<(), ProError> {
        let percents = [
            self.cpu_load_percent,
            self.memory_used_percent,
            self.min_disk_free_percent,
        ];
        if percents
            .iter()
            .any(|v| !v.is_finite() || !(0.0..=100.0).contains(v))
        {
            return Err(ProError::InvalidParam(
                "пороги в процентах должны быть в 0..=100".into(),
            ));
        }
        if !self.cpu_temp_c.is_finite()
            || !self.gpu_temp_c.is_finite()
            || self.cpu_temp_c <= 0.0
            || self.gpu_temp_c <= 0.0
        {
            return Err(ProError::InvalidParam(
                "температурные пороги должны быть конечными и > 0".into(),
            ));
        }
        if self.min_battery_percent > 100 {
            return Err(ProError::InvalidParam(
                "min_battery_percent должен быть <= 100".into(),
            ));
        }
        if self.hung_process_secs == 0 {
            return Err(ProError::InvalidParam(
                "hung_process_secs должен быть > 0".into(),
            ));
        }
        Ok(())
    }
}

/// Зависший процесс.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HungProcess {
    pub name: String,
    pub not_responding_secs: u64,
}

/// Сэмпл телеметрии.
#[derive(Debug, Clone, PartialEq)]
pub struct TelemetrySample {
    pub cpu_temp_c: Option<f32>,
    pub gpu_temp_c: Option<f32>,
    pub cpu_load_percent: f32,
    pub memory_used_percent: f32,
    pub disk_free_percent: f32,
    pub battery_percent: Option<u8>,
    pub charging: bool,
    pub hung_processes: Vec<HungProcess>,
}

/// Важность тревоги.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum AlertSeverity {
    Warning,
    Critical,
}

/// Тип тревоги телеметрии.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum AlertKind {
    CpuTemperature,
    GpuTemperature,
    CpuLoad,
    Memory,
    DiskSpace,
    Battery,
    HungProcess,
}

/// Тревога телеметрии.
#[derive(Debug, Clone, PartialEq)]
pub struct Alert {
    pub kind: AlertKind,
    pub severity: AlertSeverity,
    pub message: String,
}

fn validate_percent(value: f32, name: &str) -> Result<(), ProError> {
    if !value.is_finite() || !(0.0..=100.0).contains(&value) {
        return Err(ProError::InvalidParam(format!(
            "{name}={value} вне 0..=100"
        )));
    }
    Ok(())
}

/// Оценить сэмпл телеметрии по порогам.
pub fn evaluate_telemetry(
    sample: &TelemetrySample,
    thresholds: &Thresholds,
) -> Result<Vec<Alert>, ProError> {
    thresholds.validate()?;
    validate_percent(sample.cpu_load_percent, "cpu_load_percent")?;
    validate_percent(sample.memory_used_percent, "memory_used_percent")?;
    validate_percent(sample.disk_free_percent, "disk_free_percent")?;
    if sample.cpu_temp_c.is_some_and(|t| !t.is_finite())
        || sample.gpu_temp_c.is_some_and(|t| !t.is_finite())
    {
        return Err(ProError::InvalidParam(
            "температуры должны быть конечными".into(),
        ));
    }
    if let Some(battery) = sample.battery_percent {
        if battery > 100 {
            return Err(ProError::InvalidParam(format!(
                "battery_percent={battery} > 100"
            )));
        }
    }

    let mut alerts = Vec::new();
    if let Some(temp) = sample.cpu_temp_c {
        if temp >= thresholds.cpu_temp_c {
            alerts.push(Alert {
                kind: AlertKind::CpuTemperature,
                severity: AlertSeverity::Warning,
                message: format!(
                    "Температура CPU {temp:.1} °C >= порога {:.1} °C",
                    thresholds.cpu_temp_c
                ),
            });
        }
    }
    if let Some(temp) = sample.gpu_temp_c {
        if temp >= thresholds.gpu_temp_c {
            alerts.push(Alert {
                kind: AlertKind::GpuTemperature,
                severity: AlertSeverity::Warning,
                message: format!(
                    "Температура GPU {temp:.1} °C >= порога {:.1} °C",
                    thresholds.gpu_temp_c
                ),
            });
        }
    }
    if sample.cpu_load_percent >= thresholds.cpu_load_percent {
        alerts.push(Alert {
            kind: AlertKind::CpuLoad,
            severity: AlertSeverity::Warning,
            message: format!(
                "Загрузка CPU {:.1}% >= порога {:.1}%",
                sample.cpu_load_percent, thresholds.cpu_load_percent
            ),
        });
    }
    if sample.memory_used_percent >= thresholds.memory_used_percent {
        alerts.push(Alert {
            kind: AlertKind::Memory,
            severity: AlertSeverity::Warning,
            message: format!(
                "Использование памяти {:.1}% >= порога {:.1}%",
                sample.memory_used_percent, thresholds.memory_used_percent
            ),
        });
    }
    if sample.disk_free_percent < thresholds.min_disk_free_percent {
        alerts.push(Alert {
            kind: AlertKind::DiskSpace,
            severity: AlertSeverity::Critical,
            message: format!(
                "Свободно на диске {:.1}% < минимума {:.1}%",
                sample.disk_free_percent, thresholds.min_disk_free_percent
            ),
        });
    }
    if let Some(battery) = sample.battery_percent {
        if !sample.charging && battery < thresholds.min_battery_percent {
            alerts.push(Alert {
                kind: AlertKind::Battery,
                severity: AlertSeverity::Critical,
                message: format!(
                    "Батарея {battery}% < порога {}% (без зарядки)",
                    thresholds.min_battery_percent
                ),
            });
        }
    }
    for process in &sample.hung_processes {
        if process.not_responding_secs >= thresholds.hung_process_secs {
            alerts.push(Alert {
                kind: AlertKind::HungProcess,
                severity: AlertSeverity::Warning,
                message: format!(
                    "Процесс {} не отвечает {} с (порог {} с)",
                    process.name, process.not_responding_secs, thresholds.hung_process_secs
                ),
            });
        }
    }
    Ok(alerts)
}

/// Событие питания/безопасности для Trip Guard.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SecurityEvent {
    Boot { at_sec: i64 },
    Unlock { at_sec: i64 },
    Lock { at_sec: i64 },
}

/// Вид тревоги Trip Guard.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum TripAlertKind {
    UnauthorizedBoot,
    UnauthorizedUnlock,
}

impl TripAlertKind {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::UnauthorizedBoot => "unauthorized_boot",
            Self::UnauthorizedUnlock => "unauthorized_unlock",
        }
    }
}

/// Тревога для канала `#control`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TripAlert {
    pub kind: TripAlertKind,
    pub at_sec: i64,
    /// Готовое сообщение для `#control` (без секретов/содержимого экрана).
    pub control_message: String,
}

/// Trip Guard: тревога при несанкционированном включении/разблокировке.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct TripGuard {
    armed: bool,
    expected_wake_until_sec: Option<i64>,
    alerts: Vec<TripAlert>,
}

impl TripGuard {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn arm(&mut self) {
        self.armed = true;
    }

    pub fn disarm(&mut self) {
        self.armed = false;
        self.expected_wake_until_sec = None;
    }

    pub fn is_armed(&self) -> bool {
        self.armed
    }

    pub fn expected_wake_until_sec(&self) -> Option<i64> {
        self.expected_wake_until_sec
    }

    /// Разрешить плановое пробуждение (RTC/WoL) до `until_sec`.
    pub fn expect_wake_until(&mut self, until_sec: i64) -> Result<(), ProError> {
        if !self.armed {
            return Err(ProError::InvalidParam("Trip Guard не взведён".into()));
        }
        self.expected_wake_until_sec = Some(until_sec);
        Ok(())
    }

    pub fn alerts(&self) -> &[TripAlert] {
        &self.alerts
    }

    pub fn drain_alerts(&mut self) -> Vec<TripAlert> {
        std::mem::take(&mut self.alerts)
    }

    fn raise(&mut self, kind: TripAlertKind, at_sec: i64) -> TripAlert {
        let alert = TripAlert {
            kind,
            at_sec,
            control_message: format!("TRIP_GUARD:{}:{}", kind.as_str(), at_sec),
        };
        self.alerts.push(alert.clone());
        alert
    }

    /// Обработать событие; вернуть тревогу, если она возникла.
    pub fn on_event(&mut self, event: SecurityEvent) -> Option<TripAlert> {
        match event {
            SecurityEvent::Boot { at_sec } => {
                let expected = self.expected_wake_until_sec.take();
                if !self.armed {
                    return None;
                }
                let authorized = expected.is_some_and(|until| at_sec <= until);
                if authorized {
                    None
                } else {
                    Some(self.raise(TripAlertKind::UnauthorizedBoot, at_sec))
                }
            }
            SecurityEvent::Unlock { at_sec } => {
                if self.armed {
                    Some(self.raise(TripAlertKind::UnauthorizedUnlock, at_sec))
                } else {
                    None
                }
            }
            SecurityEvent::Lock { .. } => None,
        }
    }
}

/// Тип события файловой системы.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum HotEventKind {
    Created,
    Modified,
    Renamed,
    Deleted,
}

/// Действие для hot folder.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum HotAction {
    Index,
    Ocr,
    ForwardDocRadar,
    ForwardSnapVault,
}

/// Правило горячей папки.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HotFolderRule {
    pub name: String,
    pub path: PathBuf,
    pub events: Vec<HotEventKind>,
    /// Расширения в нижнем регистре без точки; пусто = любые файлы.
    pub extensions: Vec<String>,
    pub actions: Vec<HotAction>,
    pub enabled: bool,
}

impl HotFolderRule {
    pub fn new(
        name: impl Into<String>,
        path: impl Into<PathBuf>,
        events: Vec<HotEventKind>,
        extensions: Vec<String>,
        actions: Vec<HotAction>,
    ) -> Result<Self, ProError> {
        let name = name.into();
        if name.trim().is_empty() {
            return Err(ProError::InvalidParam(
                "имя правила hot folder не может быть пустым".into(),
            ));
        }
        let path = path.into();
        if path.as_os_str().is_empty() {
            return Err(ProError::InvalidParam("пустой путь hot folder".into()));
        }
        if path.components().any(|c| matches!(c, Component::ParentDir)) {
            return Err(ProError::InvalidParam(
                "путь hot folder не должен содержать ..".into(),
            ));
        }
        if events.is_empty() {
            return Err(ProError::InvalidParam(
                "правило должно отслеживать хотя бы одно событие".into(),
            ));
        }
        if actions.is_empty() {
            return Err(ProError::InvalidParam(
                "правило должно содержать хотя бы одно действие".into(),
            ));
        }
        let mut normalized_exts = Vec::with_capacity(extensions.len());
        for ext in extensions {
            let normalized = ext
                .trim()
                .strip_prefix('.')
                .unwrap_or(ext.trim())
                .to_lowercase();
            if normalized.is_empty()
                || normalized.len() > 16
                || !normalized.bytes().all(|b| b.is_ascii_alphanumeric())
            {
                return Err(ProError::InvalidParam(format!(
                    "некорректное расширение hot folder: {ext:?}"
                )));
            }
            normalized_exts.push(normalized);
        }
        Ok(Self {
            name,
            path,
            events,
            extensions: normalized_exts,
            actions,
            enabled: true,
        })
    }
}

/// Событие файловой системы.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FsEvent {
    pub path: PathBuf,
    pub kind: HotEventKind,
    pub at_sec: i64,
}

/// Выполненное действие hot folder.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DispatchedAction {
    pub rule: String,
    pub action: HotAction,
    pub path: PathBuf,
    pub event: HotEventKind,
}

/// Наблюдатель горячих папок (чистая логика сопоставления).
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct HotFolderWatcher {
    rules: Vec<HotFolderRule>,
}

impl HotFolderWatcher {
    /// Создать и провалидировать правила.
    pub fn new(rules: Vec<HotFolderRule>) -> Result<Self, ProError> {
        for rule in &rules {
            if rule.name.trim().is_empty()
                || rule.path.as_os_str().is_empty()
                || rule
                    .path
                    .components()
                    .any(|c| matches!(c, Component::ParentDir))
                || rule.events.is_empty()
                || rule.actions.is_empty()
            {
                return Err(ProError::InvalidParam(format!(
                    "некорректное правило hot folder {:?}",
                    rule.name
                )));
            }
        }
        Ok(Self { rules })
    }

    pub fn rules(&self) -> &[HotFolderRule] {
        &self.rules
    }

    /// Обработать событие и вернуть действия для интеграций
    /// (индексация/OCR/DocRadar/SnapVault).
    pub fn on_event(&self, event: &FsEvent) -> Vec<DispatchedAction> {
        let mut out = Vec::new();
        for rule in &self.rules {
            if !rule.enabled {
                continue;
            }
            if !event.path.starts_with(&rule.path) || event.path == rule.path {
                continue;
            }
            if !rule.events.contains(&event.kind) {
                continue;
            }
            if !rule.extensions.is_empty() {
                let ext = event
                    .path
                    .extension()
                    .and_then(|e| e.to_str())
                    .map(|e| e.to_lowercase());
                match ext {
                    Some(ext) if rule.extensions.contains(&ext) => {}
                    _ => continue,
                }
            }
            for action in &rule.actions {
                out.push(DispatchedAction {
                    rule: rule.name.clone(),
                    action: *action,
                    path: event.path.clone(),
                    event: event.kind,
                });
            }
        }
        out
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn healthy_sample() -> TelemetrySample {
        TelemetrySample {
            cpu_temp_c: Some(55.0),
            gpu_temp_c: Some(50.0),
            cpu_load_percent: 25.0,
            memory_used_percent: 40.0,
            disk_free_percent: 50.0,
            battery_percent: Some(80),
            charging: false,
            hung_processes: vec![HungProcess {
                name: "explorer.exe".into(),
                not_responding_secs: 0,
            }],
        }
    }

    #[test]
    fn healthy_sample_has_no_alerts() {
        let alerts = evaluate_telemetry(&healthy_sample(), &Thresholds::default()).unwrap();
        assert!(alerts.is_empty());
        let t = Thresholds::default();
        assert_eq!(t.cpu_temp_c, 90.0);
        assert_eq!(t.min_battery_percent, 20);
        assert_eq!(t.hung_process_secs, 30);
    }

    #[test]
    fn threshold_boundaries_trigger_alerts() {
        let t = Thresholds::default();
        // Ровно на пороге max — тревога; чуть ниже — нет.
        let mut s = healthy_sample();
        s.cpu_temp_c = Some(90.0);
        let kinds: Vec<AlertKind> = evaluate_telemetry(&s, &t)
            .unwrap()
            .iter()
            .map(|a| a.kind)
            .collect();
        assert_eq!(kinds, vec![AlertKind::CpuTemperature]);
        s.cpu_temp_c = Some(89.9);
        assert!(evaluate_telemetry(&s, &t).unwrap().is_empty());

        s.gpu_temp_c = Some(85.0);
        s.cpu_load_percent = 95.0;
        s.memory_used_percent = 92.0;
        s.hung_processes = vec![HungProcess {
            name: "app.exe".into(),
            not_responding_secs: 30,
        }];
        let alerts = evaluate_telemetry(&s, &t).unwrap();
        let kinds: Vec<AlertKind> = alerts.iter().map(|a| a.kind).collect();
        assert_eq!(
            kinds,
            vec![
                AlertKind::GpuTemperature,
                AlertKind::CpuLoad,
                AlertKind::Memory,
                AlertKind::HungProcess
            ]
        );
        assert!(alerts.iter().all(|a| a.severity == AlertSeverity::Warning));
    }

    #[test]
    fn disk_and_battery_alerts() {
        let t = Thresholds::default();
        let mut s = healthy_sample();
        // Свободно строго меньше 10% → critical.
        s.disk_free_percent = 9.9;
        s.battery_percent = Some(19);
        s.charging = false;
        let alerts = evaluate_telemetry(&s, &t).unwrap();
        let kinds: Vec<AlertKind> = alerts.iter().map(|a| a.kind).collect();
        assert_eq!(kinds, vec![AlertKind::DiskSpace, AlertKind::Battery]);
        assert!(alerts.iter().all(|a| a.severity == AlertSeverity::Critical));
        // Ровно 10% свободно / 20% батареи — без тревог.
        s.disk_free_percent = 10.0;
        s.battery_percent = Some(20);
        assert!(evaluate_telemetry(&s, &t).unwrap().is_empty());
        // На зарядке низкая батарея не тревожит.
        s.battery_percent = Some(5);
        s.charging = true;
        assert!(evaluate_telemetry(&s, &t).unwrap().is_empty());
        // Несколько зависших процессов.
        let mut s = healthy_sample();
        s.hung_processes = vec![
            HungProcess {
                name: "a.exe".into(),
                not_responding_secs: 45,
            },
            HungProcess {
                name: "b.exe".into(),
                not_responding_secs: 10,
            },
        ];
        let alerts = evaluate_telemetry(&s, &t).unwrap();
        assert_eq!(alerts.len(), 1);
        assert!(alerts[0].message.contains("a.exe"));
    }

    #[test]
    fn telemetry_validation_errors() {
        let t = Thresholds::default();
        let mut s = healthy_sample();
        s.cpu_load_percent = 101.0;
        assert!(evaluate_telemetry(&s, &t).is_err());
        let mut s = healthy_sample();
        s.memory_used_percent = -1.0;
        assert!(evaluate_telemetry(&s, &t).is_err());
        let mut s = healthy_sample();
        s.disk_free_percent = f32::NAN;
        assert!(evaluate_telemetry(&s, &t).is_err());
        let mut s = healthy_sample();
        s.cpu_temp_c = Some(f32::INFINITY);
        assert!(evaluate_telemetry(&s, &t).is_err());
        let mut s = healthy_sample();
        s.battery_percent = Some(101);
        assert!(evaluate_telemetry(&s, &t).is_err());
        // Некорректные пороги.
        let mut bad = t.clone();
        bad.cpu_temp_c = 0.0;
        assert!(evaluate_telemetry(&healthy_sample(), &bad).is_err());
        let mut bad = t.clone();
        bad.hung_process_secs = 0;
        assert!(evaluate_telemetry(&healthy_sample(), &bad).is_err());
    }

    #[test]
    fn trip_guard_unauthorized_boot_and_unlock() {
        let mut guard = TripGuard::new();
        // Не взведён — событий не тревожат.
        assert_eq!(guard.on_event(SecurityEvent::Boot { at_sec: 100 }), None);
        assert_eq!(guard.on_event(SecurityEvent::Unlock { at_sec: 110 }), None);
        assert!(guard.alerts().is_empty());
        assert!(guard.expect_wake_until(200).is_err());

        guard.arm();
        assert!(guard.is_armed());
        // Несанкционированное включение.
        let alert = guard
            .on_event(SecurityEvent::Boot { at_sec: 1_000 })
            .unwrap();
        assert_eq!(alert.kind, TripAlertKind::UnauthorizedBoot);
        assert_eq!(alert.at_sec, 1_000);
        assert_eq!(alert.control_message, "TRIP_GUARD:unauthorized_boot:1000");

        // Несанкционированная разблокировка.
        let alert = guard
            .on_event(SecurityEvent::Unlock { at_sec: 1_050 })
            .unwrap();
        assert_eq!(alert.kind, TripAlertKind::UnauthorizedUnlock);
        assert!(alert.control_message.contains("unauthorized_unlock"));

        // Блокировка — не тревога.
        assert_eq!(guard.on_event(SecurityEvent::Lock { at_sec: 1_060 }), None);
        assert_eq!(guard.alerts().len(), 2);
        let drained = guard.drain_alerts();
        assert_eq!(drained.len(), 2);
        assert!(guard.alerts().is_empty());
    }

    #[test]
    fn trip_guard_expected_wake_window() {
        let mut guard = TripGuard::new();
        guard.arm();
        guard.expect_wake_until(2_000).unwrap();
        assert_eq!(guard.expected_wake_until_sec(), Some(2_000));
        // Плановое пробуждение в окне — без тревоги, окно расходуется.
        assert_eq!(guard.on_event(SecurityEvent::Boot { at_sec: 1_990 }), None);
        assert_eq!(guard.expected_wake_until_sec(), None);
        // Повторное включение без ожидания — тревога.
        assert!(guard
            .on_event(SecurityEvent::Boot { at_sec: 2_000 })
            .is_some());

        // Включение после окна — тревога.
        guard.expect_wake_until(3_000).unwrap();
        let alert = guard
            .on_event(SecurityEvent::Boot { at_sec: 3_001 })
            .unwrap();
        assert_eq!(alert.kind, TripAlertKind::UnauthorizedBoot);

        // Разблокировка даже при ожидаемом пробуждении — тревога.
        guard.expect_wake_until(4_000).unwrap();
        let alert = guard
            .on_event(SecurityEvent::Unlock { at_sec: 3_500 })
            .unwrap();
        assert_eq!(alert.kind, TripAlertKind::UnauthorizedUnlock);

        // После disarm тревог нет, а окно сбрасывается.
        guard.expect_wake_until(5_000).unwrap();
        guard.disarm();
        assert!(!guard.is_armed());
        assert_eq!(guard.expected_wake_until_sec(), None);
        assert_eq!(guard.on_event(SecurityEvent::Boot { at_sec: 5_000 }), None);
        assert_eq!(
            guard.on_event(SecurityEvent::Unlock { at_sec: 5_100 }),
            None
        );
        assert_eq!(
            TripAlertKind::UnauthorizedBoot.as_str(),
            "unauthorized_boot"
        );
    }

    fn rule() -> HotFolderRule {
        HotFolderRule::new(
            "inbox-scan",
            "/hot/inbox",
            vec![HotEventKind::Created, HotEventKind::Renamed],
            vec!["JPG".into(), "png".into()],
            vec![HotAction::Ocr, HotAction::ForwardDocRadar],
        )
        .unwrap()
    }

    fn event(path: &str, kind: HotEventKind) -> FsEvent {
        FsEvent {
            path: PathBuf::from(path),
            kind,
            at_sec: 1_700_000_000,
        }
    }

    #[test]
    fn hot_folder_matches_events_extensions_and_actions() {
        let watcher = HotFolderWatcher::new(vec![rule()]).unwrap();
        assert_eq!(watcher.rules().len(), 1);
        let dispatched = watcher.on_event(&event("/hot/inbox/photo.JPG", HotEventKind::Created));
        assert_eq!(
            dispatched,
            vec![
                DispatchedAction {
                    rule: "inbox-scan".into(),
                    action: HotAction::Ocr,
                    path: PathBuf::from("/hot/inbox/photo.JPG"),
                    event: HotEventKind::Created,
                },
                DispatchedAction {
                    rule: "inbox-scan".into(),
                    action: HotAction::ForwardDocRadar,
                    path: PathBuf::from("/hot/inbox/photo.JPG"),
                    event: HotEventKind::Created,
                },
            ]
        );
        // Вложенная папка и Renamed тоже подходят.
        let nested = watcher.on_event(&event("/hot/inbox/sub/doc.png", HotEventKind::Renamed));
        assert_eq!(nested.len(), 2);
        assert_eq!(nested[0].event, HotEventKind::Renamed);
    }

    #[test]
    fn hot_folder_ignores_non_matching_events() {
        let watcher = HotFolderWatcher::new(vec![rule()]).unwrap();
        // Событие не из списка.
        assert!(watcher
            .on_event(&event("/hot/inbox/photo.jpg", HotEventKind::Modified))
            .is_empty());
        assert!(watcher
            .on_event(&event("/hot/inbox/photo.jpg", HotEventKind::Deleted))
            .is_empty());
        // Расширение не подходит / файла без расширения.
        assert!(watcher
            .on_event(&event("/hot/inbox/notes.txt", HotEventKind::Created))
            .is_empty());
        assert!(watcher
            .on_event(&event("/hot/inbox/README", HotEventKind::Created))
            .is_empty());
        // Другой каталог, включая похожий префикс.
        assert!(watcher
            .on_event(&event("/hot/inbox2/photo.jpg", HotEventKind::Created))
            .is_empty());
        assert!(watcher
            .on_event(&event("/hot/other/photo.jpg", HotEventKind::Created))
            .is_empty());
        // Сама папка как событие не считается файлом.
        assert!(watcher
            .on_event(&event("/hot/inbox", HotEventKind::Created))
            .is_empty());
        // Отключённое правило игнорируется.
        let mut disabled = rule();
        disabled.enabled = false;
        let watcher = HotFolderWatcher::new(vec![disabled]).unwrap();
        assert!(watcher
            .on_event(&event("/hot/inbox/photo.jpg", HotEventKind::Created))
            .is_empty());
    }

    #[test]
    fn hot_folder_multiple_rules_and_validation() {
        let any_ext = HotFolderRule::new(
            "index-all",
            "/hot/inbox",
            vec![HotEventKind::Created],
            vec![],
            vec![HotAction::Index],
        )
        .unwrap();
        let snap = HotFolderRule::new(
            "snap",
            "/hot/inbox",
            vec![HotEventKind::Created],
            vec!["jpg".into()],
            vec![HotAction::ForwardSnapVault],
        )
        .unwrap();
        let watcher = HotFolderWatcher::new(vec![rule(), any_ext, snap]).unwrap();
        let dispatched = watcher.on_event(&event("/hot/inbox/photo.jpg", HotEventKind::Created));
        // inbox-scan (2) + index-all (1) + snap (1) = 4.
        assert_eq!(dispatched.len(), 4);
        let actions: Vec<HotAction> = dispatched.iter().map(|d| d.action).collect();
        assert!(actions.contains(&HotAction::Index));
        assert!(actions.contains(&HotAction::ForwardSnapVault));

        // Валидация правил.
        assert!(HotFolderRule::new(
            "",
            "/hot/x",
            vec![HotEventKind::Created],
            vec![],
            vec![HotAction::Index]
        )
        .is_err());
        assert!(HotFolderRule::new(
            "n",
            "",
            vec![HotEventKind::Created],
            vec![],
            vec![HotAction::Index]
        )
        .is_err());
        assert!(HotFolderRule::new(
            "n",
            "/hot/../etc",
            vec![HotEventKind::Created],
            vec![],
            vec![HotAction::Index]
        )
        .is_err());
        assert!(HotFolderRule::new("n", "/hot/x", vec![], vec![], vec![HotAction::Index]).is_err());
        assert!(
            HotFolderRule::new("n", "/hot/x", vec![HotEventKind::Created], vec![], vec![]).is_err()
        );
        assert!(HotFolderRule::new(
            "n",
            "/hot/x",
            vec![HotEventKind::Created],
            vec!["bad ext".into()],
            vec![HotAction::Index]
        )
        .is_err());
        assert!(HotFolderRule::new(
            "n",
            "/hot/x",
            vec![HotEventKind::Created],
            vec!["toolongextensionname".into()],
            vec![HotAction::Index]
        )
        .is_err());
    }
}
