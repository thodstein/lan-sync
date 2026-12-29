//! Meeting & Call Scribe: два канала («Я» + «Собеседники»), структурированный
//! протокол (тезисы/задачи/сроки) и экспорт (Markdown/JSON/DocRadar).

use serde::{Deserialize, Serialize};

use crate::ProError;

/// Канал записи.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Channel {
    /// Микрофон пользователя («Я»).
    Me,
    /// WASAPI Loopback / системный звук («Собеседники»).
    Counterparts,
}

impl Channel {
    pub fn label(self) -> &'static str {
        match self {
            Self::Me => "Я",
            Self::Counterparts => "Собеседники",
        }
    }
}

/// Сегмент расшифровки речи.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TranscriptSegment {
    pub channel: Channel,
    pub start_ms: u64,
    pub end_ms: u64,
    pub speaker: String,
    pub text: String,
}

/// Задача из протокола.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct TaskItem {
    pub text: String,
    pub deadline: Option<String>,
    pub source_channel: Channel,
    pub start_ms: u64,
}

/// Статистика по каналам.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
pub struct ChannelStats {
    pub me_segments: usize,
    pub counterparts_segments: usize,
    pub me_ms: u64,
    pub counterparts_ms: u64,
}

/// Структурированный протокол встречи.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct MeetingProtocol {
    pub title: String,
    pub duration_ms: u64,
    pub participants: Vec<String>,
    pub theses: Vec<String>,
    pub tasks: Vec<TaskItem>,
    pub deadlines: Vec<String>,
    pub channel_stats: ChannelStats,
}

/// Экспорт в DocRadar.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DocRadarExport {
    pub title: String,
    pub category: &'static str,
    pub markdown: String,
    pub structured_json: String,
}

const TASK_MARKERS: &[&str] = &[
    "задача",
    "надо ",
    "нужно ",
    "необходимо",
    "сделать ",
    "подготовить",
    "отправить",
    "проверить",
    "согласовать",
    "напиши",
    "сделай",
    "todo",
    "action item",
];

const DEADLINE_TRIGGERS: &[&str] = &["до", "к", "by", "срок", "дедлайн", "deadline", "не позднее"];
const DEADLINE_KEYWORDS: &[&str] = &[
    "сегодня",
    "завтра",
    "послезавтра",
    "понедельник",
    "вторник",
    "сред",
    "четверг",
    "пятниц",
    "суббот",
    "воскрес",
    "недел",
    "месяц",
    "конца",
];

fn split_sentences(text: &str) -> Vec<&str> {
    let chars: Vec<(usize, char)> = text.char_indices().collect();
    let mut out = Vec::new();
    let mut start = 0usize;
    for (i, (idx, ch)) in chars.iter().enumerate() {
        if !matches!(ch, '.' | '!' | '?' | ';' | '\n') {
            continue;
        }
        // Точка внутри даты/числа (15.01.2027, 1.5) не завершает предложение.
        if *ch == '.' {
            let prev_digit = i > 0 && chars[i - 1].1.is_ascii_digit();
            let next_digit = i + 1 < chars.len() && chars[i + 1].1.is_ascii_digit();
            if prev_digit && next_digit {
                continue;
            }
        }
        let piece = text[start..*idx].trim();
        if !piece.is_empty() {
            out.push(piece);
        }
        start = idx + ch.len_utf8();
    }
    let tail = text[start..].trim();
    if !tail.is_empty() {
        out.push(tail);
    }
    out
}

fn clean_date_token(token: &str) -> String {
    let trimmed =
        token.trim_matches(|c: char| !c.is_alphanumeric() && c != '.' && c != '-' && c != '/');
    trimmed.trim_end_matches('.').to_string()
}

fn looks_like_date(token: &str) -> bool {
    let clean = clean_date_token(token);
    if clean.is_empty() {
        return false;
    }
    let lower = clean.to_lowercase();
    if DEADLINE_KEYWORDS.iter().any(|k| lower.contains(k)) {
        return true;
    }
    let has_digit = clean.chars().any(|c| c.is_ascii_digit());
    let has_sep = clean.contains('.') || clean.contains('-') || clean.contains('/');
    has_digit
        && has_sep
        && clean
            .chars()
            .all(|c| c.is_ascii_digit() || c == '.' || c == '-' || c == '/')
}

fn is_deadline_trigger(word: &str) -> bool {
    let cleaned: String = word
        .trim_matches(|c: char| !c.is_alphanumeric())
        .to_lowercase();
    DEADLINE_TRIGGERS
        .iter()
        .any(|t| cleaned == *t || (t.chars().count() >= 3 && cleaned.starts_with(t)))
}

/// Извлечь срок из предложения (детерминированная эвристика).
fn extract_deadline(sentence: &str) -> Option<String> {
    let tokens: Vec<&str> = sentence.split_whitespace().collect();
    for (i, token) in tokens.iter().enumerate() {
        if !looks_like_date(token) {
            continue;
        }
        let anchored = i == 0
            || is_deadline_trigger(tokens[i - 1])
            || (i >= 2
                && (is_deadline_trigger(tokens[i - 2])
                    || tokens[i - 1].to_lowercase().contains("срок")));
        if anchored {
            return Some(clean_date_token(token));
        }
    }
    None
}

fn is_task_sentence(lower: &str) -> bool {
    TASK_MARKERS.iter().any(|m| lower.contains(m))
}

/// Построить структурированный протокол из сегментов двух каналов.
pub fn build_protocol(
    title: &str,
    segments: &[TranscriptSegment],
) -> Result<MeetingProtocol, ProError> {
    if title.trim().is_empty() {
        return Err(ProError::InvalidParam("пустой заголовок встречи".into()));
    }
    let mut stats = ChannelStats::default();
    let mut duration_ms = 0u64;
    let mut participants: Vec<String> = Vec::new();
    let mut theses: Vec<String> = Vec::new();
    let mut tasks: Vec<TaskItem> = Vec::new();
    let mut deadlines: Vec<String> = Vec::new();
    let mut valid_segments = 0usize;

    for segment in segments {
        if segment.end_ms < segment.start_ms {
            return Err(ProError::InvalidParam(format!(
                "сегмент: end_ms {} < start_ms {}",
                segment.end_ms, segment.start_ms
            )));
        }
        let dur = segment.end_ms - segment.start_ms;
        duration_ms = duration_ms.max(segment.end_ms);
        match segment.channel {
            Channel::Me => {
                stats.me_segments += 1;
                stats.me_ms += dur;
            }
            Channel::Counterparts => {
                stats.counterparts_segments += 1;
                stats.counterparts_ms += dur;
            }
        }
        let speaker = segment.speaker.trim();
        if !speaker.is_empty() && !participants.iter().any(|p| p == speaker) {
            participants.push(speaker.to_string());
        }
        for sentence in split_sentences(&segment.text) {
            valid_segments += 1;
            let lower = sentence.to_lowercase();
            let deadline = extract_deadline(sentence);
            if let Some(dl) = &deadline {
                if !deadlines.contains(dl) {
                    deadlines.push(dl.clone());
                }
            }
            if is_task_sentence(&lower) {
                if !tasks.iter().any(|t| t.text == sentence) {
                    tasks.push(TaskItem {
                        text: sentence.to_string(),
                        deadline,
                        source_channel: segment.channel,
                        start_ms: segment.start_ms,
                    });
                }
            } else if sentence.chars().count() >= 12 && !theses.iter().any(|t| t == sentence) {
                theses.push(sentence.to_string());
            }
        }
    }
    if valid_segments == 0 {
        return Err(ProError::InvalidParam("нет сегментов для протокола".into()));
    }
    Ok(MeetingProtocol {
        title: title.trim().to_string(),
        duration_ms,
        participants,
        theses,
        tasks,
        deadlines,
        channel_stats: stats,
    })
}

impl MeetingProtocol {
    /// Экспорт в Markdown (детерминированный порядок разделов).
    pub fn export_markdown(&self) -> String {
        let mut out = String::new();
        out.push_str(&format!("# {}\n\n", self.title));
        out.push_str(&format!("Длительность: {} с\n\n", self.duration_ms / 1000));
        out.push_str("## Тезисы\n");
        if self.theses.is_empty() {
            out.push_str("- (нет)\n");
        } else {
            for thesis in &self.theses {
                out.push_str(&format!("- {thesis}\n"));
            }
        }
        out.push_str("\n## Задачи\n");
        if self.tasks.is_empty() {
            out.push_str("- (нет)\n");
        } else {
            for task in &self.tasks {
                let deadline = task
                    .deadline
                    .as_ref()
                    .map(|d| format!(" (срок: {d})"))
                    .unwrap_or_default();
                out.push_str(&format!(
                    "- [ ] {}{} — {}\n",
                    task.text,
                    deadline,
                    task.source_channel.label()
                ));
            }
        }
        out.push_str("\n## Сроки\n");
        if self.deadlines.is_empty() {
            out.push_str("- (нет)\n");
        } else {
            for deadline in &self.deadlines {
                out.push_str(&format!("- {deadline}\n"));
            }
        }
        out.push_str("\n## Каналы\n");
        out.push_str(&format!(
            "- Я: {} сегментов, {} мс\n- Собеседники: {} сегментов, {} мс\n",
            self.channel_stats.me_segments,
            self.channel_stats.me_ms,
            self.channel_stats.counterparts_segments,
            self.channel_stats.counterparts_ms
        ));
        if !self.participants.is_empty() {
            out.push_str(&format!("\nУчастники: {}\n", self.participants.join(", ")));
        }
        out
    }

    /// Экспорт в JSON.
    pub fn export_json(&self) -> Result<String, ProError> {
        serde_json::to_string_pretty(self).map_err(|e| ProError::Serialization(e.to_string()))
    }

    /// Экспорт в DocRadar (документ категории `meeting_protocol`).
    pub fn export_docradar(&self) -> Result<DocRadarExport, ProError> {
        Ok(DocRadarExport {
            title: self.title.clone(),
            category: "meeting_protocol",
            markdown: self.export_markdown(),
            structured_json: self.export_json()?,
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn segment(
        channel: Channel,
        start_ms: u64,
        end_ms: u64,
        speaker: &str,
        text: &str,
    ) -> TranscriptSegment {
        TranscriptSegment {
            channel,
            start_ms,
            end_ms,
            speaker: speaker.to_string(),
            text: text.to_string(),
        }
    }

    fn sample_segments() -> Vec<TranscriptSegment> {
        vec![
            segment(
                Channel::Me,
                0,
                4_000,
                "Анна",
                "Коллеги, обсудили запуск релиза. Нужно подготовить отчёт до пятницы.",
            ),
            segment(
                Channel::Counterparts,
                4_000,
                9_000,
                "Иван",
                "Согласовали бюджет на квартал. Задача: проверить договор до 15.01.2027. Надо отправить клиенту письмо.",
            ),
            segment(
                Channel::Me,
                9_000,
                12_000,
                "Анна",
                "Хорошо, сделаю рассылку до завтра.",
            ),
        ]
    }

    #[test]
    fn channels_are_counted_separately() {
        let protocol = build_protocol("Созвон по релизу", &sample_segments()).unwrap();
        assert_eq!(protocol.title, "Созвон по релизу");
        assert_eq!(protocol.duration_ms, 12_000);
        assert_eq!(protocol.channel_stats.me_segments, 2);
        assert_eq!(protocol.channel_stats.counterparts_segments, 1);
        assert_eq!(protocol.channel_stats.me_ms, 4_000 + 3_000);
        assert_eq!(protocol.channel_stats.counterparts_ms, 5_000);
        assert_eq!(protocol.participants, vec!["Анна", "Иван"]);
    }

    #[test]
    fn protocol_extracts_theses_tasks_and_deadlines() {
        let protocol = build_protocol("Созвон", &sample_segments()).unwrap();
        // Тезисы — предложения без маркеров задач.
        assert!(protocol
            .theses
            .iter()
            .any(|t| t.contains("обсудили запуск релиза")));
        assert!(protocol
            .theses
            .iter()
            .any(|t| t.contains("Согласовали бюджет")));
        assert!(!protocol
            .theses
            .iter()
            .any(|t| t.contains("Нужно подготовить")));
        // Задачи с каналами и сроками.
        assert_eq!(protocol.tasks.len(), 3, "tasks={:?}", protocol.tasks);
        let report = protocol
            .tasks
            .iter()
            .find(|t| t.text.contains("подготовить отчёт"))
            .unwrap();
        assert_eq!(report.deadline.as_deref(), Some("пятницы"));
        assert_eq!(report.source_channel, Channel::Me);
        assert_eq!(report.start_ms, 0);
        let contract = protocol
            .tasks
            .iter()
            .find(|t| t.text.contains("проверить договор"))
            .unwrap();
        assert_eq!(contract.deadline.as_deref(), Some("15.01.2027"));
        assert_eq!(contract.source_channel, Channel::Counterparts);
        let letter = protocol
            .tasks
            .iter()
            .find(|t| t.text.contains("отправить клиенту"))
            .unwrap();
        assert_eq!(letter.deadline, None);
        // Сроки собраны без дублей.
        assert!(protocol.deadlines.contains(&"пятницы".to_string()));
        assert!(protocol.deadlines.contains(&"15.01.2027".to_string()));
        assert!(protocol.deadlines.contains(&"завтра".to_string()));
    }

    #[test]
    fn export_markdown_json_and_docradar() {
        let protocol = build_protocol("Созвон", &sample_segments()).unwrap();
        let md = protocol.export_markdown();
        assert!(md.starts_with("# Созвон\n"));
        assert!(md.contains("## Тезисы"));
        assert!(md.contains("## Задачи"));
        assert!(md.contains("## Сроки"));
        assert!(md.contains("## Каналы"));
        assert!(md.contains("- [ ] Нужно подготовить отчёт до пятницы (срок: пятницы) — Я"));
        assert!(md.contains("- Я: 2 сегментов, 7000 мс"));
        assert!(md.contains("- Собеседники: 1 сегментов, 5000 мс"));

        let json = protocol.export_json().unwrap();
        let parsed: MeetingProtocol = serde_json::from_str(&json).unwrap();
        assert_eq!(parsed, protocol);
        assert!(
            json.contains("\"source_channel\": \"counterparts\"")
                || json.contains("\"source_channel\":\"counterparts\"")
        );
        assert!(json.contains("\"channel_stats\""));

        let doc = protocol.export_docradar().unwrap();
        assert_eq!(doc.title, "Созвон");
        assert_eq!(doc.category, "meeting_protocol");
        assert_eq!(doc.markdown, md);
        assert_eq!(doc.structured_json, json);
    }

    #[test]
    fn empty_or_invalid_inputs_and_empty_sections() {
        assert!(build_protocol("", &sample_segments()).is_err());
        assert!(build_protocol("Пусто", &[]).is_err());
        assert!(build_protocol("Пусто", &[segment(Channel::Me, 10, 0, "Я", "текст")]).is_err());
        // Сегмент с пустым текстом не даёт предложений → ошибка.
        assert!(build_protocol("Пусто", &[segment(Channel::Me, 0, 100, "Я", "   ")]).is_err());

        // Только тезисы, без задач — экспорт содержит «(нет)».
        let protocol = build_protocol(
            "Только тезисы",
            &[segment(
                Channel::Counterparts,
                0,
                3_000,
                "Иван",
                "Мы обсудили планы на следующий квартал.",
            )],
        )
        .unwrap();
        assert_eq!(protocol.tasks.len(), 0);
        assert_eq!(protocol.theses.len(), 1);
        let md = protocol.export_markdown();
        assert!(md.contains("## Задачи\n- (нет)"));
        assert!(md.contains("## Сроки\n- (нет)"));
    }

    #[test]
    fn english_tasks_and_duplicate_sentences() {
        let segments = vec![segment(
            Channel::Counterparts,
            0,
            5_000,
            "Alice",
            "We reviewed the roadmap. TODO: send the report by 2027-01-20. TODO: send the report by 2027-01-20.",
        )];
        let protocol = build_protocol("Sync", &segments).unwrap();
        assert_eq!(protocol.tasks.len(), 1);
        assert_eq!(protocol.tasks[0].deadline.as_deref(), Some("2027-01-20"));
        assert!(protocol
            .theses
            .iter()
            .any(|t| t.contains("reviewed the roadmap")));
        assert_eq!(protocol.deadlines, vec!["2027-01-20".to_string()]);
    }
}
