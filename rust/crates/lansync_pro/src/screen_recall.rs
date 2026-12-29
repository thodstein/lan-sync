//! Local Screen Recall: кольцевой буфер 7–14 дней, dedupe по хэшу кадра,
//! чёрный список окон, Panic Lock-зачистка.

use std::collections::VecDeque;

use crate::ProError;

/// Минимальный срок хранения кадров: 7 дней.
pub const MIN_RETENTION_DAYS: u32 = 7;
/// Максимальный срок хранения кадров: 14 дней.
pub const MAX_RETENTION_DAYS: u32 = 14;
/// Ключевые слова чёрного списка окон по умолчанию.
pub const DEFAULT_RECALL_BLACKLIST: &[&str] = &[
    "keepass",
    "bitwarden",
    "1password",
    "lastpass",
    "password",
    "парол",
    "сбербанк",
    "sberbank",
    "тинькофф",
    "tinkoff",
    "bank",
    "банк",
    "docradar",
    "vault",
    "kdbx",
];

/// Метаданные кадра (сам кадр/OCR хранится в зашифрованном сторе).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FrameMeta {
    pub captured_at_sec: i64,
    pub frame_hash: u64,
    pub window_title: String,
    pub app_name: String,
    pub size_bytes: u64,
    pub ocr_text: String,
}

/// Результат добавления кадра.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecallPushOutcome {
    Stored { index: usize, evicted: usize },
    DuplicateSkipped,
    Blacklisted,
    Locked,
}

/// Отчёт Panic Lock.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PanicLockReport {
    pub frames_cleared: usize,
    pub bytes_cleared: u64,
}

/// Счётчики буфера.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct RecallStats {
    pub stored_total: u64,
    pub evicted_total: u64,
    pub duplicate_skipped: u64,
    pub blacklisted_skipped: u64,
    pub locked_skipped: u64,
}

/// Кольцевой буфер Screen Recall.
#[derive(Debug, Clone)]
pub struct ScreenRecallBuffer {
    retention_days: u32,
    blacklist: Vec<String>,
    max_frames: usize,
    max_total_bytes: u64,
    frames: VecDeque<FrameMeta>,
    total_bytes: u64,
    last_seen_hash: Option<u64>,
    locked: bool,
    stats: RecallStats,
}

impl ScreenRecallBuffer {
    /// Создать буфер: срок 7..=14 дней, лимиты кадров/байт > 0.
    pub fn new(
        retention_days: u32,
        max_frames: usize,
        max_total_bytes: u64,
    ) -> Result<Self, ProError> {
        if !(MIN_RETENTION_DAYS..=MAX_RETENTION_DAYS).contains(&retention_days) {
            return Err(ProError::InvalidParam(format!(
                "retention_days={retention_days} вне 7..=14"
            )));
        }
        if max_frames == 0 || max_total_bytes == 0 {
            return Err(ProError::InvalidParam(
                "лимиты max_frames и max_total_bytes должны быть > 0".into(),
            ));
        }
        Ok(Self {
            retention_days,
            blacklist: DEFAULT_RECALL_BLACKLIST
                .iter()
                .map(|s| s.to_string())
                .collect(),
            max_frames,
            max_total_bytes,
            frames: VecDeque::new(),
            total_bytes: 0,
            last_seen_hash: None,
            locked: false,
            stats: RecallStats::default(),
        })
    }

    /// Добавить свои ключевые слова к чёрному списку.
    pub fn with_blacklist(mut self, keywords: impl IntoIterator<Item = String>) -> Self {
        for keyword in keywords {
            let lower = keyword.trim().to_lowercase();
            if !lower.is_empty() && !self.blacklist.contains(&lower) {
                self.blacklist.push(lower);
            }
        }
        self
    }

    pub fn retention_days(&self) -> u32 {
        self.retention_days
    }

    pub fn retention_secs(&self) -> i64 {
        i64::from(self.retention_days) * 86_400
    }

    pub fn len(&self) -> usize {
        self.frames.len()
    }

    pub fn is_empty(&self) -> bool {
        self.frames.is_empty()
    }

    pub fn total_bytes(&self) -> u64 {
        self.total_bytes
    }

    pub fn is_locked(&self) -> bool {
        self.locked
    }

    pub fn frames(&self) -> &VecDeque<FrameMeta> {
        &self.frames
    }

    pub fn stats(&self) -> RecallStats {
        self.stats
    }

    pub fn blacklist(&self) -> &[String] {
        &self.blacklist
    }

    /// Окно в чёрном списке (менеджеры паролей/банки/DocRadar/STRICT_LOCAL).
    pub fn is_blacklisted(&self, frame: &FrameMeta) -> bool {
        let title = frame.window_title.to_lowercase();
        let app = frame.app_name.to_lowercase();
        self.blacklist
            .iter()
            .any(|k| title.contains(k) || app.contains(k))
    }

    fn evict_front(&mut self) -> bool {
        if let Some(front) = self.frames.pop_front() {
            self.total_bytes = self.total_bytes.saturating_sub(front.size_bytes);
            self.stats.evicted_total += 1;
            true
        } else {
            false
        }
    }

    /// Добавить кадр.
    ///
    /// Порядок: блокировка Panic Lock → чёрный список → dedupe по хэшу
    /// предыдущего кадра → вытеснение по сроку хранения/лимитам → запись.
    pub fn push(&mut self, frame: FrameMeta) -> Result<RecallPushOutcome, ProError> {
        if self.locked {
            self.stats.locked_skipped += 1;
            return Ok(RecallPushOutcome::Locked);
        }
        if frame.size_bytes > self.max_total_bytes {
            return Err(ProError::InvalidParam(format!(
                "кадр {} байт больше лимита хранилища {} байт",
                frame.size_bytes, self.max_total_bytes
            )));
        }
        if self.is_blacklisted(&frame) {
            self.stats.blacklisted_skipped += 1;
            // Сбрасываем dedupe, чтобы возврат к обычному окну записался.
            self.last_seen_hash = None;
            return Ok(RecallPushOutcome::Blacklisted);
        }
        if self.last_seen_hash == Some(frame.frame_hash) {
            self.stats.duplicate_skipped += 1;
            return Ok(RecallPushOutcome::DuplicateSkipped);
        }
        let retention = self.retention_secs();
        let cutoff = frame.captured_at_sec.saturating_sub(retention);
        let mut evicted = 0usize;
        while let Some(front) = self.frames.front() {
            if front.captured_at_sec < cutoff {
                self.evict_front();
                evicted += 1;
            } else {
                break;
            }
        }
        while !self.frames.is_empty()
            && (self.frames.len() >= self.max_frames
                || self.total_bytes + frame.size_bytes > self.max_total_bytes)
        {
            self.evict_front();
            evicted += 1;
        }
        self.total_bytes += frame.size_bytes;
        self.last_seen_hash = Some(frame.frame_hash);
        self.frames.push_back(frame);
        self.stats.stored_total += 1;
        Ok(RecallPushOutcome::Stored {
            index: self.frames.len() - 1,
            evicted,
        })
    }

    /// Ротация по текущему времени: удалить кадры старше срока хранения.
    pub fn rotate(&mut self, now_sec: i64) -> usize {
        let cutoff = now_sec.saturating_sub(self.retention_secs());
        let mut evicted = 0;
        while let Some(front) = self.frames.front() {
            if front.captured_at_sec < cutoff {
                self.evict_front();
                evicted += 1;
            } else {
                break;
            }
        }
        evicted
    }

    /// Panic Lock: мгновенно зачистить буфер и запретить запись до `unlock`.
    pub fn panic_lock(&mut self) -> PanicLockReport {
        let report = PanicLockReport {
            frames_cleared: self.frames.len(),
            bytes_cleared: self.total_bytes,
        };
        self.frames.clear();
        self.total_bytes = 0;
        self.last_seen_hash = None;
        self.locked = true;
        report
    }

    /// Снять Panic Lock (после повторной аутентификации пользователя).
    pub fn unlock(&mut self) {
        self.locked = false;
        self.last_seen_hash = None;
    }

    /// Поиск по OCR-тексту/заголовку (регистронезависимо).
    pub fn search(&self, query: &str) -> Vec<usize> {
        let needle = query.trim().to_lowercase();
        if needle.is_empty() {
            return Vec::new();
        }
        self.frames
            .iter()
            .enumerate()
            .filter_map(|(i, f)| {
                if f.ocr_text.to_lowercase().contains(&needle)
                    || f.window_title.to_lowercase().contains(&needle)
                {
                    Some(i)
                } else {
                    None
                }
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const DAY: i64 = 86_400;

    fn frame(at: i64, hash: u64, title: &str, size: u64) -> FrameMeta {
        FrameMeta {
            captured_at_sec: at,
            frame_hash: hash,
            window_title: title.to_string(),
            app_name: "app.exe".to_string(),
            size_bytes: size,
            ocr_text: format!("текст кадра {title}"),
        }
    }

    fn buffer() -> ScreenRecallBuffer {
        ScreenRecallBuffer::new(7, 100, 1_000_000).unwrap()
    }

    #[test]
    fn retention_days_bounds() {
        assert!(ScreenRecallBuffer::new(7, 10, 1000).is_ok());
        assert!(ScreenRecallBuffer::new(14, 10, 1000).is_ok());
        assert!(ScreenRecallBuffer::new(6, 10, 1000).is_err());
        assert!(ScreenRecallBuffer::new(15, 10, 1000).is_err());
        assert!(ScreenRecallBuffer::new(7, 0, 1000).is_err());
        assert!(ScreenRecallBuffer::new(7, 10, 0).is_err());
        let buf = buffer();
        assert_eq!(buf.retention_days(), 7);
        assert_eq!(buf.retention_secs(), 7 * DAY);
        assert!(buf.is_empty());
    }

    #[test]
    fn dedupe_by_frame_hash() {
        let mut buf = buffer();
        assert_eq!(
            buf.push(frame(100, 111, "Doc", 1000)).unwrap(),
            RecallPushOutcome::Stored {
                index: 0,
                evicted: 0
            }
        );
        // Тот же хэш подряд → пропуск.
        assert_eq!(
            buf.push(frame(105, 111, "Doc", 1000)).unwrap(),
            RecallPushOutcome::DuplicateSkipped
        );
        assert_eq!(buf.len(), 1);
        // Новый кадр.
        assert_eq!(
            buf.push(frame(110, 222, "Doc", 1000)).unwrap(),
            RecallPushOutcome::Stored {
                index: 1,
                evicted: 0
            }
        );
        // Возврат к старому хэшу после смены кадра — новое изменение экрана.
        assert_eq!(
            buf.push(frame(120, 111, "Doc", 1000)).unwrap(),
            RecallPushOutcome::Stored {
                index: 2,
                evicted: 0
            }
        );
        let stats = buf.stats();
        assert_eq!(stats.stored_total, 3);
        assert_eq!(stats.duplicate_skipped, 1);
        assert_eq!(buf.total_bytes(), 3000);
    }

    #[test]
    fn blacklisted_windows_are_not_stored() {
        let mut buf = buffer().with_blacklist(["my-secret-window".to_string()]);
        for (title, app) in [
            ("KeePassXC — База", "KeePassXC.exe"),
            ("Сбербанк Онлайн", "browser.exe"),
            ("Тинькофф", "browser.exe"),
            ("Отчёт", "DocRadar.exe"),
            ("my-secret-window", "notes.exe"),
        ] {
            let mut f = frame(100, 999, title, 500);
            f.app_name = app.to_string();
            assert_eq!(
                buf.push(f).unwrap(),
                RecallPushOutcome::Blacklisted,
                "{title}"
            );
        }
        assert!(buf.is_empty());
        assert_eq!(buf.stats().blacklisted_skipped, 5);
        // После чёрного списка обычный кадр с тем же хэшем записывается.
        assert!(matches!(
            buf.push(frame(200, 999, "Обычное окно", 500)).unwrap(),
            RecallPushOutcome::Stored { .. }
        ));
        assert!(buf.blacklist().contains(&"my-secret-window".to_string()));
    }

    #[test]
    fn retention_evicts_old_frames_on_push_and_rotate() {
        let mut buf = buffer();
        buf.push(frame(0, 1, "A", 100)).unwrap();
        // Ровно 7 суток — ещё хранится.
        assert_eq!(
            buf.push(frame(7 * DAY, 2, "B", 100)).unwrap(),
            RecallPushOutcome::Stored {
                index: 1,
                evicted: 0
            }
        );
        // +1 секунда сверх 7 суток от первого кадра → вытеснение.
        let out = buf.push(frame(7 * DAY + 1, 3, "C", 100)).unwrap();
        assert_eq!(
            out,
            RecallPushOutcome::Stored {
                index: 1,
                evicted: 1
            }
        );
        assert_eq!(buf.len(), 2);
        assert_eq!(buf.frames()[0].frame_hash, 2);
        assert_eq!(buf.total_bytes(), 200);
        assert_eq!(buf.stats().evicted_total, 1);

        // Ротация по now_sec.
        let evicted = buf.rotate(7 * DAY + 1 + 7 * DAY);
        // Кадр 2 (7*DAY) старше cutoff (7*DAY+1) → удалён; кадр 3 остаётся.
        assert_eq!(evicted, 1);
        assert_eq!(buf.len(), 1);
        assert_eq!(buf.frames()[0].frame_hash, 3);
    }

    #[test]
    fn max_frames_and_byte_limits_evict_fifo() {
        let mut buf = ScreenRecallBuffer::new(7, 2, 10_000).unwrap();
        buf.push(frame(1, 1, "A", 100)).unwrap();
        buf.push(frame(2, 2, "B", 100)).unwrap();
        let out = buf.push(frame(3, 3, "C", 100)).unwrap();
        assert_eq!(
            out,
            RecallPushOutcome::Stored {
                index: 1,
                evicted: 1
            }
        );
        assert_eq!(buf.len(), 2);
        assert_eq!(buf.frames()[0].frame_hash, 2);
        assert_eq!(buf.frames()[1].frame_hash, 3);

        // Лимит байт: 3 кадра по 4000 при лимите 10000 → остаётся 2.
        let mut byte_buf = ScreenRecallBuffer::new(7, 100, 10_000).unwrap();
        byte_buf.push(frame(1, 1, "A", 4_000)).unwrap();
        byte_buf.push(frame(2, 2, "B", 4_000)).unwrap();
        // +4000 = 12000 > 10000 → вытесняется первый.
        assert_eq!(
            byte_buf.push(frame(3, 3, "C", 4_000)).unwrap(),
            RecallPushOutcome::Stored {
                index: 1,
                evicted: 1
            }
        );
        assert_eq!(byte_buf.total_bytes(), 8_000);
        // Слишком большой кадр отклоняется.
        assert!(byte_buf.push(frame(4, 4, "D", 10_001)).is_err());
    }

    #[test]
    fn panic_lock_clears_and_blocks_until_unlock() {
        let mut buf = buffer();
        buf.push(frame(1, 1, "A", 100)).unwrap();
        buf.push(frame(2, 2, "B", 250)).unwrap();
        let report = buf.panic_lock();
        assert_eq!(
            report,
            PanicLockReport {
                frames_cleared: 2,
                bytes_cleared: 350
            }
        );
        assert!(buf.is_empty());
        assert_eq!(buf.total_bytes(), 0);
        assert!(buf.is_locked());
        // Пока заблокировано — новые кадры не пишутся.
        assert_eq!(
            buf.push(frame(3, 3, "C", 100)).unwrap(),
            RecallPushOutcome::Locked
        );
        assert!(buf.is_empty());
        assert_eq!(buf.stats().locked_skipped, 1);
        // Повторный Panic Lock на пустом буфере.
        assert_eq!(
            buf.panic_lock(),
            PanicLockReport {
                frames_cleared: 0,
                bytes_cleared: 0
            }
        );
        // Разблокировка возобновляет запись.
        buf.unlock();
        assert!(!buf.is_locked());
        assert_eq!(
            buf.push(frame(4, 3, "C", 100)).unwrap(),
            RecallPushOutcome::Stored {
                index: 0,
                evicted: 0
            }
        );
    }

    #[test]
    fn search_finds_ocr_and_title_case_insensitively() {
        let mut buf = buffer();
        let mut f1 = frame(1, 1, "Договор", 10);
        f1.ocr_text = "Счёт на оплату № 42".to_string();
        buf.push(f1).unwrap();
        buf.push(frame(2, 2, "Браузер", 10)).unwrap();
        assert_eq!(buf.search("счёт"), vec![0]);
        assert_eq!(buf.search("БРАУЗЕР"), vec![1]);
        assert!(buf.search("отсутствует").is_empty());
        assert!(buf.search("   ").is_empty());
    }
}
