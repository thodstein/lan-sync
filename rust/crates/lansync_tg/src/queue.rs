//! Очередь `sync_queue_tg`: PENDING → UPLOADING → COMPLETED/FAILED с retry и
//! пятью Telegram-топиками.

use serde::{Deserialize, Serialize};

use crate::TgError;

/// Пять топиков закрытой супергруппы с форумами.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Topic {
    InboxMedia,
    IndexSync,
    OnDemand,
    Control,
    AiChat,
}

impl Topic {
    pub const ALL: [Topic; 5] = [
        Topic::InboxMedia,
        Topic::IndexSync,
        Topic::OnDemand,
        Topic::Control,
        Topic::AiChat,
    ];

    pub fn as_str(self) -> &'static str {
        match self {
            Self::InboxMedia => "#inbox_media",
            Self::IndexSync => "#index_sync",
            Self::OnDemand => "#on_demand",
            Self::Control => "#control",
            Self::AiChat => "#ai_chat",
        }
    }

    pub fn parse(value: &str) -> Result<Self, TgError> {
        match value {
            "#inbox_media" | "inbox_media" => Ok(Self::InboxMedia),
            "#index_sync" | "index_sync" => Ok(Self::IndexSync),
            "#on_demand" | "on_demand" => Ok(Self::OnDemand),
            "#control" | "control" => Ok(Self::Control),
            "#ai_chat" | "ai_chat" => Ok(Self::AiChat),
            other => Err(TgError::InvalidTopic(other.to_string())),
        }
    }
}

/// Статус элемента очереди.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum QueueStatus {
    Pending,
    Uploading,
    Completed,
    Failed,
}

/// Элемент очереди загрузки.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct QueueItem {
    pub id: u64,
    pub asset_id: String,
    pub chunk_index: u32,
    pub topic: Topic,
    pub size_bytes: u64,
    pub status: QueueStatus,
    pub attempts: u32,
    pub max_attempts: u32,
    pub last_error: Option<String>,
}

/// Персистентная (JSON-сериализуемая) очередь синхронизации.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct SyncQueue {
    items: Vec<QueueItem>,
    next_id: u64,
}

impl Default for SyncQueue {
    fn default() -> Self {
        Self::new()
    }
}

impl SyncQueue {
    pub fn new() -> Self {
        Self {
            items: Vec::new(),
            next_id: 1,
        }
    }

    pub fn items(&self) -> &[QueueItem] {
        &self.items
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    pub fn items_for_topic(&self, topic: Topic) -> Vec<&QueueItem> {
        self.items.iter().filter(|i| i.topic == topic).collect()
    }

    pub fn get(&self, id: u64) -> Option<&QueueItem> {
        self.items.iter().find(|i| i.id == id)
    }

    /// Добавить элемент в очередь (статус PENDING).
    pub fn enqueue(
        &mut self,
        asset_id: impl Into<String>,
        chunk_index: u32,
        topic: Topic,
        size_bytes: u64,
        max_attempts: u32,
    ) -> Result<u64, TgError> {
        let asset_id = asset_id.into();
        if asset_id.trim().is_empty() {
            return Err(TgError::Queue("asset_id не может быть пустым".into()));
        }
        if max_attempts == 0 {
            return Err(TgError::Queue("max_attempts должен быть >= 1".into()));
        }
        let id = self.next_id;
        self.next_id = self
            .next_id
            .checked_add(1)
            .ok_or_else(|| TgError::Queue("переполнение next_id".into()))?;
        self.items.push(QueueItem {
            id,
            asset_id,
            chunk_index,
            topic,
            size_bytes,
            status: QueueStatus::Pending,
            attempts: 0,
            max_attempts,
            last_error: None,
        });
        Ok(id)
    }

    /// Взять первый PENDING-элемент указанного топика и перевести в UPLOADING.
    ///
    /// Увеличивает `attempts`; элементы, исчерпавшие попытки, не выдаются.
    pub fn claim_next(&mut self, topic: Topic) -> Option<QueueItem> {
        let item = self.items.iter_mut().find(|i| {
            i.topic == topic && i.status == QueueStatus::Pending && i.attempts < i.max_attempts
        })?;
        item.status = QueueStatus::Uploading;
        item.attempts += 1;
        Some(item.clone())
    }

    /// Завершить загрузку (UPLOADING → COMPLETED).
    pub fn complete(&mut self, id: u64) -> Result<(), TgError> {
        let item = self
            .items
            .iter_mut()
            .find(|i| i.id == id)
            .ok_or_else(|| TgError::Queue(format!("элемент {id} не найден")))?;
        if item.status != QueueStatus::Uploading {
            return Err(TgError::Queue(format!(
                "элемент {id}: завершить можно только UPLOADING (текущий {:?})",
                item.status
            )));
        }
        item.status = QueueStatus::Completed;
        item.last_error = None;
        Ok(())
    }

    /// Зафиксировать ошибку загрузки (UPLOADING → PENDING при остатке попыток
    /// или FAILED). Возвращает новый статус.
    pub fn fail(&mut self, id: u64, error: impl Into<String>) -> Result<QueueStatus, TgError> {
        let item = self
            .items
            .iter_mut()
            .find(|i| i.id == id)
            .ok_or_else(|| TgError::Queue(format!("элемент {id} не найден")))?;
        if item.status != QueueStatus::Uploading {
            return Err(TgError::Queue(format!(
                "элемент {id}: ошибка допустима только для UPLOADING (текущий {:?})",
                item.status
            )));
        }
        item.last_error = Some(error.into());
        if item.attempts >= item.max_attempts {
            item.status = QueueStatus::Failed;
        } else {
            item.status = QueueStatus::Pending;
        }
        Ok(item.status)
    }

    /// Ручной повтор FAILED-элемента (сброс попыток и ошибки).
    pub fn retry_failed(&mut self, id: u64) -> Result<(), TgError> {
        let item = self
            .items
            .iter_mut()
            .find(|i| i.id == id)
            .ok_or_else(|| TgError::Queue(format!("элемент {id} не найден")))?;
        if item.status != QueueStatus::Failed {
            return Err(TgError::Queue(format!(
                "элемент {id}: повтор возможен только для FAILED (текущий {:?})",
                item.status
            )));
        }
        item.status = QueueStatus::Pending;
        item.attempts = 0;
        item.last_error = None;
        Ok(())
    }

    /// Количество элементов по статусам: [Pending, Uploading, Completed, Failed].
    pub fn status_counts(&self) -> [usize; 4] {
        let mut counts = [0usize; 4];
        for item in &self.items {
            let idx = match item.status {
                QueueStatus::Pending => 0,
                QueueStatus::Uploading => 1,
                QueueStatus::Completed => 2,
                QueueStatus::Failed => 3,
            };
            counts[idx] += 1;
        }
        counts
    }

    pub fn to_json(&self) -> Result<String, TgError> {
        serde_json::to_string(self).map_err(|e| TgError::Serialization(e.to_string()))
    }

    pub fn from_json(json: &str) -> Result<Self, TgError> {
        serde_json::from_str(json).map_err(|e| TgError::Serialization(e.to_string()))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn five_topics_names_and_parse() {
        assert_eq!(Topic::ALL.len(), 5);
        let names: Vec<&str> = Topic::ALL.iter().map(|t| t.as_str()).collect();
        assert_eq!(
            names,
            vec![
                "#inbox_media",
                "#index_sync",
                "#on_demand",
                "#control",
                "#ai_chat"
            ]
        );
        for t in Topic::ALL {
            assert_eq!(Topic::parse(t.as_str()).unwrap(), t);
            assert_eq!(Topic::parse(&t.as_str()[1..]).unwrap(), t);
        }
        assert!(matches!(
            Topic::parse("#unknown"),
            Err(TgError::InvalidTopic(_))
        ));
    }

    #[test]
    fn happy_path_pending_uploading_completed() {
        let mut q = SyncQueue::new();
        assert!(q.is_empty());
        let id = q.enqueue("asset-1", 0, Topic::InboxMedia, 1024, 3).unwrap();
        assert_eq!(id, 1);
        assert_eq!(q.status_counts(), [1, 0, 0, 0]);
        // claim только для своего топика.
        assert!(q.claim_next(Topic::Control).is_none());
        let claimed = q.claim_next(Topic::InboxMedia).unwrap();
        assert_eq!(claimed.id, id);
        assert_eq!(claimed.status, QueueStatus::Uploading);
        assert_eq!(claimed.attempts, 1);
        assert!(q.claim_next(Topic::InboxMedia).is_none());
        q.complete(id).unwrap();
        assert_eq!(q.get(id).unwrap().status, QueueStatus::Completed);
        assert_eq!(q.status_counts(), [0, 0, 1, 0]);
    }

    #[test]
    fn fail_retries_then_marks_failed_and_manual_retry_works() {
        let mut q = SyncQueue::new();
        let id = q.enqueue("a", 1, Topic::IndexSync, 10, 2).unwrap();
        // 1-я попытка: ошибка → PENDING.
        q.claim_next(Topic::IndexSync).unwrap();
        assert_eq!(q.fail(id, "network timeout").unwrap(), QueueStatus::Pending);
        assert_eq!(q.get(id).unwrap().attempts, 1);
        assert_eq!(
            q.get(id).unwrap().last_error.as_deref(),
            Some("network timeout")
        );
        // 2-я попытка: ошибка → FAILED (исчерпан max_attempts=2).
        q.claim_next(Topic::IndexSync).unwrap();
        assert_eq!(q.fail(id, "flood wait").unwrap(), QueueStatus::Failed);
        assert_eq!(q.get(id).unwrap().attempts, 2);
        // FAILED больше не выдаётся.
        assert!(q.claim_next(Topic::IndexSync).is_none());
        assert_eq!(q.status_counts(), [0, 0, 0, 1]);
        // Ручной повтор сбрасывает попытки.
        q.retry_failed(id).unwrap();
        let again = q.get(id).unwrap();
        assert_eq!(again.status, QueueStatus::Pending);
        assert_eq!(again.attempts, 0);
        assert!(again.last_error.is_none());
        assert!(q.claim_next(Topic::IndexSync).is_some());
    }

    #[test]
    fn invalid_transitions_and_validation() {
        let mut q = SyncQueue::new();
        assert!(q.enqueue("", 0, Topic::Control, 1, 1).is_err());
        assert!(q.enqueue("x", 0, Topic::Control, 1, 0).is_err());
        let id = q.enqueue("x", 0, Topic::Control, 1, 1).unwrap();
        // Нельзя завершить/провалить PENDING.
        assert!(q.complete(id).is_err());
        assert!(q.fail(id, "e").is_err());
        assert!(q.retry_failed(id).is_err());
        assert!(q.complete(999).is_err());
        // После COMPLETED нельзя снова fail/retry.
        q.claim_next(Topic::Control).unwrap();
        q.complete(id).unwrap();
        assert!(q.fail(id, "late").is_err());
        assert!(q.retry_failed(id).is_err());
        assert!(q.complete(id).is_err());
    }

    #[test]
    fn topic_ordering_and_filtering() {
        let mut q = SyncQueue::new();
        let a = q.enqueue("a", 0, Topic::OnDemand, 5, 1).unwrap();
        let b = q.enqueue("b", 0, Topic::OnDemand, 5, 1).unwrap();
        let c = q.enqueue("c", 0, Topic::Control, 5, 1).unwrap();
        assert_eq!(q.items_for_topic(Topic::OnDemand).len(), 2);
        assert_eq!(q.items_for_topic(Topic::AiChat).len(), 0);
        let first = q.claim_next(Topic::OnDemand).unwrap();
        assert_eq!(first.id, a);
        let second = q.claim_next(Topic::OnDemand).unwrap();
        assert_eq!(second.id, b);
        let ctrl = q.claim_next(Topic::Control).unwrap();
        assert_eq!(ctrl.id, c);
    }

    #[test]
    fn json_roundtrip_preserves_queue_and_status() {
        let mut q = SyncQueue::new();
        let id1 = q.enqueue("asset-a", 0, Topic::InboxMedia, 100, 3).unwrap();
        let _ = q.enqueue("asset-b", 1, Topic::AiChat, 200, 2).unwrap();
        q.claim_next(Topic::InboxMedia).unwrap();
        q.complete(id1).unwrap();
        let json = q.to_json().unwrap();
        assert!(json.contains("PENDING"));
        assert!(json.contains("COMPLETED"));
        let restored = SyncQueue::from_json(&json).unwrap();
        assert_eq!(restored, q);
        // Следующий id не конфликтует.
        let mut restored = restored;
        assert_eq!(
            restored
                .enqueue("asset-c", 0, Topic::Control, 1, 1)
                .unwrap(),
            3
        );
        assert!(SyncQueue::from_json("{not json").is_err());
    }
}
