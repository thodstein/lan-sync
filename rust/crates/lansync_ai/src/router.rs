//! `AiRouter`: конфиг 15 типов провайдеров, fallback chain по приоритету,
//! rate limit, health/latency/tokens/errors и Privacy-совместимость.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::privacy::PrivacyLevel;

/// Сколько подряд ошибок переводят провайдера в `Down` + cooldown.
pub const DOWN_AFTER_CONSECUTIVE_FAILURES: u32 = 3;
/// Cooldown по умолчанию после серии ошибок (30 секунд).
pub const DEFAULT_COOLDOWN_MS: u64 = 30_000;

/// Тип AI-провайдера (облачные, локальные, Telegram-бот).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ProviderKind {
    Gemini,
    Groq,
    Cerebras,
    OpenRouter,
    Cloudflare,
    SambaNova,
    Nvidia,
    Ovh,
    CustomOpenAi,
    OpenAiLocal,
    Ollama,
    LmStudio,
    MistralRs,
    LlamaCpp,
    TelegramBot,
}

impl ProviderKind {
    pub const ALL: [ProviderKind; 15] = [
        Self::Gemini,
        Self::Groq,
        Self::Cerebras,
        Self::OpenRouter,
        Self::Cloudflare,
        Self::SambaNova,
        Self::Nvidia,
        Self::Ovh,
        Self::CustomOpenAi,
        Self::OpenAiLocal,
        Self::Ollama,
        Self::LmStudio,
        Self::MistralRs,
        Self::LlamaCpp,
        Self::TelegramBot,
    ];

    /// Локальный провайдер (модель на устройстве, данные не покидают ПК).
    pub fn is_local(self) -> bool {
        matches!(
            self,
            Self::OpenAiLocal | Self::Ollama | Self::LmStudio | Self::MistralRs | Self::LlamaCpp
        )
    }

    /// Облачный провайдер (не локальный и не Telegram-бот).
    pub fn is_cloud(self) -> bool {
        !self.is_local() && !self.is_bot()
    }

    /// Telegram-бот (тоже удалённый канал).
    pub fn is_bot(self) -> bool {
        matches!(self, Self::TelegramBot)
    }

    pub fn as_str(self) -> &'static str {
        match self {
            Self::Gemini => "gemini",
            Self::Groq => "groq",
            Self::Cerebras => "cerebras",
            Self::OpenRouter => "openrouter",
            Self::Cloudflare => "cloudflare",
            Self::SambaNova => "sambanova",
            Self::Nvidia => "nvidia",
            Self::Ovh => "ovh",
            Self::CustomOpenAi => "custom_openai",
            Self::OpenAiLocal => "openai_local",
            Self::Ollama => "ollama",
            Self::LmStudio => "lm_studio",
            Self::MistralRs => "mistral_rs",
            Self::LlamaCpp => "llama_cpp",
            Self::TelegramBot => "telegram_bot",
        }
    }

    pub fn default_base_url(self) -> &'static str {
        match self {
            Self::Gemini => "https://generativelanguage.googleapis.com/v1beta",
            Self::Groq => "https://api.groq.com/openai/v1",
            Self::Cerebras => "https://api.cerebras.ai/v1",
            Self::OpenRouter => "https://openrouter.ai/api/v1",
            Self::Cloudflare => "https://api.cloudflare.com/client/v4/accounts/{account_id}/ai/v1",
            Self::SambaNova => "https://api.sambanova.ai/v1",
            Self::Nvidia => "https://integrate.api.nvidia.com/v1",
            Self::Ovh => "https://oai.endpoints.kepler.ai.cloud.ovh.net/v1",
            Self::CustomOpenAi => "",
            Self::OpenAiLocal => "http://127.0.0.1:8080/v1",
            Self::Ollama => "http://127.0.0.1:11434/v1",
            Self::LmStudio => "http://127.0.0.1:1234/v1",
            Self::MistralRs => "http://127.0.0.1:1235/v1",
            Self::LlamaCpp => "http://127.0.0.1:8080/v1",
            Self::TelegramBot => "https://api.telegram.org/bot",
        }
    }

    pub fn protocol(self) -> ProviderProtocol {
        match self {
            Self::Gemini => ProviderProtocol::GeminiGenerateContent,
            Self::TelegramBot => ProviderProtocol::TelegramBot,
            _ => ProviderProtocol::OpenAiChatCompletions,
        }
    }

    pub fn default_model(self) -> &'static str {
        match self {
            Self::Gemini => "gemini-2.5-flash",
            Self::Groq => "llama-3.3-70b-versatile",
            Self::Cerebras => "llama-3.3-70b",
            Self::OpenRouter => "meta-llama/llama-3.1-8b-instruct:free",
            Self::Cloudflare => "@cf/meta/llama-3.1-8b-instruct",
            Self::SambaNova => "Meta-Llama-3.3-70B-Instruct",
            Self::Nvidia => "meta/llama-3.3-70b-instruct",
            Self::Ovh => "Meta-Llama-3_3-70B-Instruct",
            Self::CustomOpenAi => "custom-model",
            Self::OpenAiLocal => "local-model",
            Self::Ollama => "qwen2.5:7b",
            Self::LmStudio => "local-model",
            Self::MistralRs => "qwen2.5-vl-7b",
            Self::LlamaCpp => "qwen2.5-vl-7b-q4_k_m",
            Self::TelegramBot => "telegram-bot",
        }
    }

    pub fn default_supports_vision(self) -> bool {
        matches!(
            self,
            Self::Gemini
                | Self::OpenRouter
                | Self::OpenAiLocal
                | Self::Ollama
                | Self::LmStudio
                | Self::MistralRs
                | Self::LlamaCpp
                | Self::CustomOpenAi
        )
    }
}

/// Протокол общения с провайдером.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ProviderProtocol {
    GeminiGenerateContent,
    OpenAiChatCompletions,
    TelegramBot,
}

/// Конфигурация провайдера. API-ключ не хранится: только ссылка
/// `api_key_ref` на запись в защищённом хранилище.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ProviderConfig {
    pub id: String,
    pub kind: ProviderKind,
    pub endpoint: String,
    pub model_id: String,
    pub api_key_ref: Option<String>,
    pub supports_vision: bool,
    /// Меньше = выше приоритет в fallback chain.
    pub priority: u32,
    /// Локальный лимит запросов/мин (0 = без лимита).
    pub rate_limit_rpm: u32,
    pub enabled: bool,
}

impl ProviderConfig {
    pub fn new(id: impl Into<String>, kind: ProviderKind) -> Self {
        Self {
            id: id.into(),
            kind,
            endpoint: kind.default_base_url().to_string(),
            model_id: kind.default_model().to_string(),
            api_key_ref: None,
            supports_vision: kind.default_supports_vision(),
            priority: 100,
            rate_limit_rpm: 0,
            enabled: true,
        }
    }

    pub fn with_priority(mut self, priority: u32) -> Self {
        self.priority = priority;
        self
    }

    pub fn with_vision(mut self, supports_vision: bool) -> Self {
        self.supports_vision = supports_vision;
        self
    }

    pub fn with_rate_limit_rpm(mut self, rpm: u32) -> Self {
        self.rate_limit_rpm = rpm;
        self
    }

    pub fn with_endpoint(mut self, endpoint: impl Into<String>) -> Self {
        self.endpoint = endpoint.into();
        self
    }

    pub fn with_model(mut self, model_id: impl Into<String>) -> Self {
        self.model_id = model_id.into();
        self
    }

    pub fn with_api_key_ref(mut self, key_ref: impl Into<String>) -> Self {
        self.api_key_ref = Some(key_ref.into());
        self
    }

    pub fn with_enabled(mut self, enabled: bool) -> Self {
        self.enabled = enabled;
        self
    }

    fn endpoint_is_secure(&self) -> bool {
        if self.endpoint.starts_with("https://") {
            return true;
        }
        // Локальные модели могут работать по HTTP только на loopback.
        self.kind.is_local()
            && (self.endpoint.starts_with("http://127.0.0.1")
                || self.endpoint.starts_with("http://localhost")
                || self.endpoint.starts_with("http://[::1]"))
    }

    /// Проверить конфигурацию (id, endpoint, модель, безопасность URL).
    pub fn validate(&self) -> Result<(), RouterError> {
        if self.id.trim().is_empty() {
            return Err(RouterError::Config("id не может быть пустым".into()));
        }
        if self.model_id.trim().is_empty() {
            return Err(RouterError::Config(format!("{}: пустой model_id", self.id)));
        }
        if self.endpoint.trim().is_empty() {
            return Err(RouterError::Config(format!("{}: пустой endpoint", self.id)));
        }
        if !self.endpoint_is_secure() {
            return Err(RouterError::Config(format!(
                "{}: небезопасный endpoint {} (нужен https, либо http на loopback для локальных)",
                self.id, self.endpoint
            )));
        }
        Ok(())
    }
}

/// Ошибка маршрутизатора/провайдера.
#[derive(Debug, Clone, thiserror::Error, PartialEq, Eq)]
pub enum RouterError {
    #[error("некорректная конфигурация провайдера: {0}")]
    Config(String),
    #[error("дублирующийся id провайдера: {0}")]
    DuplicateProvider(String),
    #[error("нет доступных провайдеров")]
    NoProviders,
    #[error("HTTP 429 (rate limit): {0}")]
    RateLimited(String),
    #[error("HTTP {0} (server error): {1}")]
    ServerError(u16, String),
    #[error("сетевая ошибка: {0}")]
    Network(String),
    #[error("HTTP {status}: {message}")]
    ClientError { status: u16, message: String },
    #[error("ошибка провайдера: {0}")]
    Provider(String),
}

impl RouterError {
    /// Классифицировать HTTP-статус ответа провайдера.
    pub fn from_http_status(status: u16, message: &str) -> Self {
        match status {
            429 => Self::RateLimited(message.to_string()),
            500..=599 => Self::ServerError(status, message.to_string()),
            400..=499 => Self::ClientError {
                status,
                message: message.to_string(),
            },
            other => Self::Provider(format!("HTTP {other}: {message}")),
        }
    }

    /// Нужно ли пробовать следующего провайдера.
    pub fn is_fallbackable(&self) -> bool {
        matches!(
            self,
            Self::RateLimited(_) | Self::ServerError(_, _) | Self::Network(_)
        )
    }
}

/// Запрос к AI-провайдеру.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AiRequest {
    pub prompt: String,
    pub privacy: PrivacyLevel,
    pub require_vision: bool,
}

impl AiRequest {
    pub fn new(prompt: impl Into<String>, privacy: PrivacyLevel) -> Self {
        Self {
            prompt: prompt.into(),
            privacy,
            require_vision: false,
        }
    }

    pub fn with_vision(mut self, require_vision: bool) -> Self {
        self.require_vision = require_vision;
        self
    }
}

/// Ответ, возвращаемый адаптером провайдера.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RawResponse {
    pub text: String,
    pub prompt_tokens: u32,
    pub completion_tokens: u32,
    pub latency_ms: u64,
}

/// Ответ роутера с указанием фактического провайдера.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct AiResponse {
    pub provider_id: String,
    pub text: String,
    pub prompt_tokens: u32,
    pub completion_tokens: u32,
    pub latency_ms: u64,
}

/// Состояние здоровья провайдера.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HealthState {
    Healthy,
    Degraded,
    Down,
}

/// Счётчики провайдера.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ProviderHealth {
    pub total_requests: u64,
    pub total_success: u64,
    pub total_errors: u64,
    pub consecutive_failures: u32,
    pub total_prompt_tokens: u64,
    pub total_completion_tokens: u64,
    pub total_latency_ms: u64,
    pub last_latency_ms: Option<u64>,
    pub last_error: Option<String>,
    pub cooldown_until_ms: u64,
}

impl ProviderHealth {
    pub fn state(&self) -> HealthState {
        if self.consecutive_failures >= DOWN_AFTER_CONSECUTIVE_FAILURES {
            HealthState::Down
        } else if self.consecutive_failures > 0 {
            HealthState::Degraded
        } else {
            HealthState::Healthy
        }
    }

    pub fn total_tokens(&self) -> u64 {
        self.total_prompt_tokens + self.total_completion_tokens
    }

    pub fn success_rate(&self) -> f32 {
        if self.total_requests == 0 {
            1.0
        } else {
            self.total_success as f32 / self.total_requests as f32
        }
    }

    pub fn avg_latency_ms(&self) -> Option<u64> {
        self.total_latency_ms.checked_div(self.total_success)
    }
}

/// Окно локального rate limit (1 минута).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RateWindow {
    pub window: u64,
    pub count: u32,
}

/// Маршрутизатор AI-запросов с fallback chain.
#[derive(Debug, Clone)]
pub struct AiRouter {
    providers: Vec<ProviderConfig>,
    health: HashMap<String, ProviderHealth>,
    rate: HashMap<String, RateWindow>,
    cooldown_ms: u64,
}

impl Default for AiRouter {
    fn default() -> Self {
        Self::new()
    }
}

impl AiRouter {
    pub fn new() -> Self {
        Self {
            providers: Vec::new(),
            health: HashMap::new(),
            rate: HashMap::new(),
            cooldown_ms: DEFAULT_COOLDOWN_MS,
        }
    }

    pub fn with_cooldown_ms(mut self, cooldown_ms: u64) -> Self {
        self.cooldown_ms = cooldown_ms;
        self
    }

    /// Добавить провайдера (валидирует конфиг и уникальность id).
    pub fn add_provider(&mut self, config: ProviderConfig) -> Result<(), RouterError> {
        config.validate()?;
        if self.providers.iter().any(|p| p.id == config.id) {
            return Err(RouterError::DuplicateProvider(config.id));
        }
        self.providers.push(config);
        Ok(())
    }

    pub fn providers(&self) -> &[ProviderConfig] {
        &self.providers
    }

    pub fn health(&self, provider_id: &str) -> Option<&ProviderHealth> {
        self.health.get(provider_id)
    }

    /// Все подходящие провайдеры (без учёта cooldown), отсортированные по
    /// приоритету (меньше = раньше), затем по id.
    ///
    /// Для `StrictLocal` облако и Telegram-боты исключаются полностью.
    pub fn eligible_providers(
        &self,
        privacy: PrivacyLevel,
        require_vision: bool,
    ) -> Vec<&ProviderConfig> {
        let mut list: Vec<&ProviderConfig> = self
            .providers
            .iter()
            .filter(|p| p.enabled)
            .filter(|p| !require_vision || p.supports_vision)
            .filter(|p| privacy != PrivacyLevel::StrictLocal || p.kind.is_local())
            .collect();
        list.sort_by(|a, b| a.priority.cmp(&b.priority).then_with(|| a.id.cmp(&b.id)));
        list
    }

    fn is_available_at(&self, provider: &ProviderConfig, now_ms: u64) -> bool {
        self.health
            .get(&provider.id)
            .is_none_or(|h| now_ms >= h.cooldown_until_ms)
    }

    /// Fallback chain с учётом privacy, vision и cooldown.
    pub fn ordered_chain(
        &self,
        privacy: PrivacyLevel,
        require_vision: bool,
        now_ms: u64,
    ) -> Vec<&ProviderConfig> {
        self.eligible_providers(privacy, require_vision)
            .into_iter()
            .filter(|p| self.is_available_at(p, now_ms))
            .collect()
    }

    /// Выполнить запрос с fallback по цепочке.
    ///
    /// Провайдеры вызываются в порядке приоритета; 429/5xx/сетевая ошибка
    /// переводят запрос к следующему, 4xx (кроме 429) возвращаются сразу.
    /// Каждый вызов и ошибка учитываются в health-счётчиках; после 3 ошибок
    /// подряд провайдер уходит в cooldown.
    pub fn execute(
        &mut self,
        request: &AiRequest,
        now_ms: u64,
        invoke: &mut dyn FnMut(&ProviderConfig, &AiRequest) -> Result<RawResponse, RouterError>,
    ) -> Result<AiResponse, RouterError> {
        let chain: Vec<ProviderConfig> = self
            .ordered_chain(request.privacy, request.require_vision, now_ms)
            .into_iter()
            .cloned()
            .collect();
        if chain.is_empty() {
            return Err(RouterError::NoProviders);
        }
        let cooldown_ms = self.cooldown_ms;
        let mut last_error: Option<RouterError> = None;
        for provider in chain {
            if provider.rate_limit_rpm > 0 {
                let window = now_ms / 60_000;
                let entry = self
                    .rate
                    .entry(provider.id.clone())
                    .or_insert(RateWindow { window, count: 0 });
                if entry.window != window {
                    entry.window = window;
                    entry.count = 0;
                }
                if entry.count >= provider.rate_limit_rpm {
                    last_error = Some(RouterError::RateLimited(format!(
                        "локальный лимит {} rpm исчерпан для {}",
                        provider.rate_limit_rpm, provider.id
                    )));
                    continue;
                }
                entry.count += 1;
            }
            let health = self.health.entry(provider.id.clone()).or_default();
            health.total_requests += 1;
            match invoke(&provider, request) {
                Ok(raw) => {
                    health.total_success += 1;
                    health.consecutive_failures = 0;
                    health.total_prompt_tokens += u64::from(raw.prompt_tokens);
                    health.total_completion_tokens += u64::from(raw.completion_tokens);
                    health.total_latency_ms += raw.latency_ms;
                    health.last_latency_ms = Some(raw.latency_ms);
                    health.cooldown_until_ms = 0;
                    return Ok(AiResponse {
                        provider_id: provider.id.clone(),
                        text: raw.text,
                        prompt_tokens: raw.prompt_tokens,
                        completion_tokens: raw.completion_tokens,
                        latency_ms: raw.latency_ms,
                    });
                }
                Err(err) => {
                    health.total_errors += 1;
                    health.consecutive_failures = health.consecutive_failures.saturating_add(1);
                    health.last_error = Some(err.to_string());
                    if health.consecutive_failures >= DOWN_AFTER_CONSECUTIVE_FAILURES {
                        health.cooldown_until_ms = now_ms.saturating_add(cooldown_ms);
                    }
                    if err.is_fallbackable() {
                        last_error = Some(err);
                        continue;
                    }
                    return Err(err);
                }
            }
        }
        Err(last_error.unwrap_or(RouterError::NoProviders))
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn ok(_provider: &ProviderConfig, text: &str) -> Result<RawResponse, RouterError> {
        Ok(RawResponse {
            text: text.to_string(),
            prompt_tokens: 10,
            completion_tokens: 5,
            latency_ms: 120,
        })
    }

    fn router_with_chain() -> AiRouter {
        let mut router = AiRouter::new();
        router
            .add_provider(
                ProviderConfig::new("gemini", ProviderKind::Gemini)
                    .with_priority(10)
                    .with_api_key_ref("secret/gemini"),
            )
            .unwrap();
        router
            .add_provider(
                ProviderConfig::new("groq", ProviderKind::Groq)
                    .with_priority(20)
                    .with_api_key_ref("secret/groq"),
            )
            .unwrap();
        router
            .add_provider(
                ProviderConfig::new("openrouter", ProviderKind::OpenRouter).with_priority(30),
            )
            .unwrap();
        router
            .add_provider(ProviderConfig::new("ollama", ProviderKind::Ollama).with_priority(40))
            .unwrap();
        router
    }

    #[test]
    fn all_fifteen_provider_kinds_configured() {
        assert_eq!(ProviderKind::ALL.len(), 15);
        let names: Vec<&str> = ProviderKind::ALL.iter().map(|k| k.as_str()).collect();
        for expected in [
            "gemini",
            "groq",
            "cerebras",
            "openrouter",
            "cloudflare",
            "sambanova",
            "nvidia",
            "ovh",
            "custom_openai",
            "openai_local",
            "ollama",
            "lm_studio",
            "mistral_rs",
            "llama_cpp",
            "telegram_bot",
        ] {
            assert!(names.contains(&expected), "нет провайдера {expected}");
        }
        assert!(ProviderKind::Ollama.is_local());
        assert!(!ProviderKind::Ollama.is_cloud());
        assert!(ProviderKind::Gemini.is_cloud());
        assert!(ProviderKind::TelegramBot.is_bot());
        assert!(!ProviderKind::TelegramBot.is_cloud());
        assert_eq!(
            ProviderKind::Gemini.protocol(),
            ProviderProtocol::GeminiGenerateContent
        );
        assert_eq!(
            ProviderKind::Groq.protocol(),
            ProviderProtocol::OpenAiChatCompletions
        );
        assert_eq!(
            ProviderKind::TelegramBot.protocol(),
            ProviderProtocol::TelegramBot
        );
        assert!(ProviderKind::Cloudflare
            .default_base_url()
            .starts_with("https://"));
        assert_eq!(
            ProviderKind::Ollama.default_base_url(),
            "http://127.0.0.1:11434/v1"
        );
        assert_eq!(
            ProviderKind::LmStudio.default_base_url(),
            "http://127.0.0.1:1234/v1"
        );
    }

    #[test]
    fn provider_config_validation_and_endpoint_security() {
        assert!(ProviderConfig::new("g", ProviderKind::Gemini)
            .validate()
            .is_ok());
        // Облако обязано быть https.
        let bad_cloud = ProviderConfig::new("g", ProviderKind::Gemini)
            .with_endpoint("http://api.example.com/v1");
        assert!(bad_cloud.validate().is_err());
        // Локальный http разрешён только на loopback.
        let local = ProviderConfig::new("o", ProviderKind::Ollama)
            .with_endpoint("http://127.0.0.1:11434/v1");
        assert!(local.validate().is_ok());
        let bad_local = ProviderConfig::new("o", ProviderKind::Ollama)
            .with_endpoint("http://192.168.1.5:11434/v1");
        assert!(bad_local.validate().is_err());
        let https_local =
            ProviderConfig::new("o", ProviderKind::Ollama).with_endpoint("https://gpu.local/v1");
        assert!(https_local.validate().is_ok());
        assert!(ProviderConfig::new("", ProviderKind::Gemini)
            .validate()
            .is_err());
        assert!(ProviderConfig::new("c", ProviderKind::CustomOpenAi)
            .validate()
            .is_err()); // пустой endpoint
        let custom = ProviderConfig::new("c", ProviderKind::CustomOpenAi)
            .with_endpoint("https://api.deepseek.com/v1");
        assert!(custom.validate().is_ok());
        let custom = custom.with_model("deepseek-chat");
        assert_eq!(custom.model_id, "deepseek-chat");
        assert!(!custom.with_enabled(false).enabled);
        assert!(
            !ProviderConfig::new("o", ProviderKind::Ollama)
                .with_vision(false)
                .supports_vision
        );
        assert!(
            ProviderConfig::new("o", ProviderKind::Ollama)
                .with_rate_limit_rpm(5)
                .rate_limit_rpm
                == 5
        );
        assert_eq!(
            ProviderConfig::new("x", ProviderKind::Ollama)
                .with_priority(7)
                .priority,
            7
        );
    }

    #[test]
    fn router_add_duplicate_and_bad_config() {
        let mut r = router_with_chain();
        assert_eq!(r.providers().len(), 4);
        let dup = r.add_provider(ProviderConfig::new("gemini", ProviderKind::Gemini));
        assert_eq!(dup, Err(RouterError::DuplicateProvider("gemini".into())));
        let bad = r
            .add_provider(ProviderConfig::new("bad", ProviderKind::Groq).with_endpoint("http://x"));
        assert!(matches!(bad, Err(RouterError::Config(_))));
    }

    #[test]
    fn priority_ordering_privacy_and_vision_filters() {
        let mut r = router_with_chain();
        r.add_provider(
            ProviderConfig::new("deepseek", ProviderKind::CustomOpenAi)
                .with_endpoint("https://api.deepseek.com/v1")
                .with_priority(5)
                .with_vision(false),
        )
        .unwrap();
        r.add_provider(
            ProviderConfig::new("telegram", ProviderKind::TelegramBot)
                .with_priority(1)
                .with_vision(false),
        )
        .unwrap();
        r.add_provider(ProviderConfig::new("disabled", ProviderKind::Ollama).with_enabled(false))
            .unwrap();

        let chain = r.eligible_providers(PrivacyLevel::FullCloud, false);
        let ids: Vec<&str> = chain.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(
            ids,
            vec![
                "telegram",
                "deepseek",
                "gemini",
                "groq",
                "openrouter",
                "ollama"
            ]
        );

        // STRICT_LOCAL: только локальные.
        let strict = r.eligible_providers(PrivacyLevel::StrictLocal, false);
        let ids: Vec<&str> = strict.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, vec!["ollama"]);

        // Vision: Groq по умолчанию без vision, поэтому исключён.
        let vision = r.eligible_providers(PrivacyLevel::FullCloud, true);
        let ids: Vec<&str> = vision.iter().map(|p| p.id.as_str()).collect();
        assert_eq!(ids, vec!["gemini", "openrouter", "ollama"]);
        assert!(vision.iter().all(|p| p.supports_vision));

        // SANITIZED_CLOUD разрешает облако (санитизация уже выполнена шлюзом).
        let sanitized = r.eligible_providers(PrivacyLevel::SanitizedCloud, false);
        assert!(sanitized.iter().any(|p| p.id == "gemini"));
        assert!(router_with_chain()
            .ordered_chain(PrivacyLevel::StrictLocal, true, 0)
            .iter()
            .all(|p| p.kind.is_local()));
    }

    #[test]
    fn fallback_on_429_5xx_and_network_keeps_session() {
        let mut r = router_with_chain();
        let req = AiRequest::new("привет", PrivacyLevel::SanitizedCloud);
        let mut calls: Vec<String> = Vec::new();
        let mut invoke =
            |p: &ProviderConfig, _req: &AiRequest| -> Result<RawResponse, RouterError> {
                calls.push(p.id.clone());
                match p.id.as_str() {
                    "gemini" => Err(RouterError::from_http_status(429, "quota exceeded")),
                    "groq" => Err(RouterError::from_http_status(503, "overloaded")),
                    "openrouter" => Err(RouterError::Network("timeout".into())),
                    _ => ok(p, "привет от ollama"),
                }
            };
        let resp = r.execute(&req, 1_000, &mut invoke).unwrap();
        assert_eq!(resp.provider_id, "ollama");
        assert_eq!(resp.text, "привет от ollama");
        assert_eq!(resp.prompt_tokens, 10);
        assert_eq!(resp.completion_tokens, 5);
        assert_eq!(calls, vec!["gemini", "groq", "openrouter", "ollama"]);

        // Счётчики: 3 ошибки упавших, 1 успех у ollama.
        let gemini = r.health("gemini").unwrap();
        assert_eq!(gemini.total_requests, 1);
        assert_eq!(gemini.total_errors, 1);
        assert_eq!(gemini.consecutive_failures, 1);
        assert_eq!(gemini.state(), HealthState::Degraded);
        assert!(gemini.last_error.as_ref().unwrap().contains("429"));
        assert_eq!(gemini.total_success, 0);
        assert_eq!(gemini.success_rate(), 0.0);
        let ollama = r.health("ollama").unwrap();
        assert_eq!(ollama.total_success, 1);
        assert_eq!(ollama.total_tokens(), 15);
        assert_eq!(ollama.avg_latency_ms(), Some(120));
        assert_eq!(ollama.last_latency_ms, Some(120));
        assert_eq!(ollama.state(), HealthState::Healthy);
        assert_eq!(ollama.success_rate(), 1.0);
        // Следующий запрос начнёт с Gemini снова (сессия сохранена).
        let resp = r.execute(&req, 2_000, &mut |p, _| ok(p, "ok")).unwrap();
        assert_eq!(resp.provider_id, "gemini");
        assert_eq!(r.health("gemini").unwrap().consecutive_failures, 0);
    }

    #[test]
    fn client_errors_do_not_fall_back() {
        let mut r = router_with_chain();
        let req = AiRequest::new("x", PrivacyLevel::FullCloud);
        let mut calls = 0;
        let mut invoke =
            |_p: &ProviderConfig, _req: &AiRequest| -> Result<RawResponse, RouterError> {
                calls += 1;
                Err(RouterError::from_http_status(400, "bad request"))
            };
        let err = r.execute(&req, 1_000, &mut invoke).unwrap_err();
        assert_eq!(
            err,
            RouterError::ClientError {
                status: 400,
                message: "bad request".into()
            }
        );
        assert_eq!(calls, 1);
        assert!(!err.is_fallbackable());

        // 401 тоже не fallback.
        let err401 = RouterError::from_http_status(401, "unauthorized");
        assert!(!err401.is_fallbackable());
        assert!(RouterError::from_http_status(429, "x").is_fallbackable());
        assert!(RouterError::from_http_status(500, "x").is_fallbackable());
        assert!(RouterError::Network("x".into()).is_fallbackable());
        assert_eq!(
            RouterError::from_http_status(502, "bad gw"),
            RouterError::ServerError(502, "bad gw".into())
        );
    }

    #[test]
    fn all_failures_return_last_error() {
        let mut r = router_with_chain();
        let req = AiRequest::new("x", PrivacyLevel::StrictLocal);
        // Только ollama в цепочке.
        let mut calls = 0;
        let mut invoke =
            |_p: &ProviderConfig, _req: &AiRequest| -> Result<RawResponse, RouterError> {
                calls += 1;
                Err(RouterError::Network("offline".into()))
            };
        let err = r.execute(&req, 1_000, &mut invoke).unwrap_err();
        assert_eq!(err, RouterError::Network("offline".into()));
        assert_eq!(calls, 1);
        // Нет локальных провайдеров → NoProviders.
        let mut empty = AiRouter::new();
        empty
            .add_provider(ProviderConfig::new("gemini", ProviderKind::Gemini))
            .unwrap();
        let err = empty
            .execute(&req, 0, &mut |_, _| {
                Ok(RawResponse {
                    text: String::new(),
                    prompt_tokens: 0,
                    completion_tokens: 0,
                    latency_ms: 0,
                })
            })
            .unwrap_err();
        assert_eq!(err, RouterError::NoProviders);
        assert_eq!(
            AiRouter::new()
                .execute(&req, 0, &mut |_, _| unreachable!())
                .unwrap_err(),
            RouterError::NoProviders
        );
    }

    #[test]
    fn local_rate_limit_skips_provider_and_resets_next_minute() {
        let mut r = AiRouter::new();
        r.add_provider(
            ProviderConfig::new("gemini", ProviderKind::Gemini)
                .with_priority(1)
                .with_rate_limit_rpm(1),
        )
        .unwrap();
        r.add_provider(
            ProviderConfig::new("groq", ProviderKind::Groq)
                .with_priority(2)
                .with_rate_limit_rpm(1),
        )
        .unwrap();
        let req = AiRequest::new("q", PrivacyLevel::SanitizedCloud);
        // Первый вызов в окне 0: gemini успешен.
        let first = r
            .execute(&req, 1_000, &mut |p, _| ok(p, "from-gemini"))
            .unwrap();
        assert_eq!(first.provider_id, "gemini");
        // Второй вызов в том же окне: gemini пропущен по локальному лимиту → groq.
        let second = r
            .execute(&req, 2_000, &mut |p, _| ok(p, "from-groq"))
            .unwrap();
        assert_eq!(second.provider_id, "groq");
        assert_eq!(r.health("gemini").unwrap().total_requests, 1);
        // Через минуту окно сбрасывается.
        let third = r.execute(&req, 61_000, &mut |p, _| ok(p, "again")).unwrap();
        assert_eq!(third.provider_id, "gemini");
        let fourth = r.execute(&req, 61_500, &mut |p, _| ok(p, "x")).unwrap();
        assert_eq!(fourth.provider_id, "groq");
        // Если оба исчерпаны (gemini и groq уже вызваны в этом окне) —
        // RateLimited без вызова провайдеров.
        let mut called = 0;
        let err = r
            .execute(&req, 61_700, &mut |_p, _| {
                called += 1;
                Ok(RawResponse {
                    text: String::new(),
                    prompt_tokens: 0,
                    completion_tokens: 0,
                    latency_ms: 0,
                })
            })
            .unwrap_err();
        assert!(matches!(err, RouterError::RateLimited(_)));
        assert_eq!(called, 0);
    }

    #[test]
    fn cooldown_after_three_consecutive_failures() {
        let mut r = router_with_chain().with_cooldown_ms(10_000);
        let req = AiRequest::new("q", PrivacyLevel::SanitizedCloud);
        // Три раунда: gemini падает 500, groq отвечает.
        for round in 0..3u64 {
            let resp = r
                .execute(&req, round * 100, &mut |p, _| {
                    if p.id == "gemini" {
                        Err(RouterError::ServerError(500, "down".into()))
                    } else {
                        ok(p, p.id.as_str())
                    }
                })
                .unwrap();
            assert_eq!(resp.provider_id, "groq");
        }
        let g = r.health("gemini").unwrap();
        assert_eq!(g.consecutive_failures, 3);
        assert_eq!(g.state(), HealthState::Down);
        // Третий (последний) раунд был в now_ms = 200.
        assert_eq!(g.cooldown_until_ms, 200 + 10_000);
        // Во время cooldown gemini отсутствует в цепочке и не вызывается.
        let chain = r.ordered_chain(PrivacyLevel::SanitizedCloud, false, 5_000);
        assert_eq!(chain[0].id, "groq");
        assert!(chain.iter().all(|p| p.id != "gemini"));
        let mut calls = Vec::new();
        let mut invoke =
            |p: &ProviderConfig, _req: &AiRequest| -> Result<RawResponse, RouterError> {
                calls.push(p.id.clone());
                ok(p, "ok")
            };
        let resp = r.execute(&req, 5_000, &mut invoke).unwrap();
        assert_eq!(resp.provider_id, "groq");
        assert_eq!(calls, vec!["groq"]);
        // После cooldown (now >= 10_200) gemini снова доступен.
        let chain = r.ordered_chain(PrivacyLevel::SanitizedCloud, false, 10_200);
        assert_eq!(chain[0].id, "gemini");
        let resp = r.execute(&req, 10_200, &mut |p, _| ok(p, "back")).unwrap();
        assert_eq!(resp.provider_id, "gemini");
        assert_eq!(r.health("gemini").unwrap().state(), HealthState::Healthy);
        assert_eq!(r.health("gemini").unwrap().cooldown_until_ms, 0);
    }

    #[test]
    fn strict_local_never_calls_cloud_even_if_invoke_would_fallback() {
        let mut r = router_with_chain();
        let req = AiRequest::new("личное", PrivacyLevel::StrictLocal).with_vision(true);
        let mut called = Vec::new();
        let resp = r
            .execute(&req, 0, &mut |p, _| -> Result<RawResponse, RouterError> {
                called.push(p.id.clone());
                if !p.kind.is_local() {
                    panic!("облачный провайдер не должен вызываться при STRICT_LOCAL");
                }
                ok(p, "локально")
            })
            .unwrap();
        assert_eq!(resp.provider_id, "ollama");
        assert_eq!(called, vec!["ollama"]);
    }
}
