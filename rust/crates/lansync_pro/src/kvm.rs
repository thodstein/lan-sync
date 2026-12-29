//! Zero-Lag KVM: бюджет задержки <150 мс, Privacy Curtain, выбор энкодера и
//! оценка битрейта.

use crate::ProError;

/// Жёсткий бюджет задержки KVM: строго меньше 150 мс.
pub const KVM_LATENCY_BUDGET_MS: f32 = 150.0;
/// Минимальный битрейт (кбит/с).
pub const MIN_BITRATE_KBPS: u32 = 500;
/// Максимальный битрейт (кбит/с).
pub const MAX_BITRATE_KBPS: u32 = 50_000;
/// Целевые биты на пиксель на кадр для оценки битрейта LAN.
const BITS_PER_PIXEL: f32 = 0.1;

/// Разбивка задержки по этапам (мс).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct LatencyBudget {
    pub capture_ms: f32,
    pub encode_ms: f32,
    pub network_ms: f32,
    pub decode_ms: f32,
    pub input_ms: f32,
}

impl LatencyBudget {
    /// Суммарная задержка (мс).
    pub fn total_ms(&self) -> f32 {
        self.capture_ms + self.encode_ms + self.network_ms + self.decode_ms + self.input_ms
    }

    fn validate(&self) -> Result<(), ProError> {
        let parts = [
            self.capture_ms,
            self.encode_ms,
            self.network_ms,
            self.decode_ms,
            self.input_ms,
        ];
        if parts.iter().any(|v| !v.is_finite() || *v < 0.0) {
            return Err(ProError::InvalidParam(
                "компоненты задержки должны быть конечными и >= 0".into(),
            ));
        }
        Ok(())
    }
}

/// Запас по бюджету задержки.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct LatencyMargin {
    pub total_ms: f32,
    pub headroom_ms: f32,
}

/// Проверить бюджет задержки: сумма строго меньше 150 мс.
pub fn evaluate_latency(budget: &LatencyBudget) -> Result<LatencyMargin, ProError> {
    budget.validate()?;
    let total = budget.total_ms();
    if total >= KVM_LATENCY_BUDGET_MS {
        return Err(ProError::LatencyOverBudget { total_ms: total });
    }
    Ok(LatencyMargin {
        total_ms: total,
        headroom_ms: KVM_LATENCY_BUDGET_MS - total,
    })
}

/// Тип видеокодера.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EncoderKind {
    Nvenc,
    MediaFoundation,
    Software,
}

/// Выбранный энкодер и параметры потока.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct EncoderChoice {
    pub kind: EncoderKind,
    pub codec: &'static str,
    pub max_bitrate_kbps: u32,
    pub resolution: (u32, u32),
    pub fps: u32,
}

/// Выбрать энкодер: NVENC при наличии, иначе Media Foundation (Windows).
/// Для разрешений ≥ 2560×1440 на NVENC используется HEVC, иначе H.264.
pub fn choose_encoder(
    width: u32,
    height: u32,
    fps: u32,
    nvenc_available: bool,
) -> Result<EncoderChoice, ProError> {
    if width == 0 || height == 0 {
        return Err(ProError::InvalidParam("разрешение должно быть > 0".into()));
    }
    if !(1..=120).contains(&fps) {
        return Err(ProError::InvalidParam(format!("fps={fps} вне 1..=120")));
    }
    let kind = if nvenc_available {
        EncoderKind::Nvenc
    } else {
        EncoderKind::MediaFoundation
    };
    let codec = if nvenc_available && width.saturating_mul(height) >= 2560 * 1440 {
        "HEVC"
    } else {
        "H.264"
    };
    let pixels = f64::from(width) * f64::from(height) * f64::from(fps);
    let kbps = (pixels * f64::from(BITS_PER_PIXEL) / 1000.0).round();
    let max_bitrate_kbps = (kbps as u32).clamp(MIN_BITRATE_KBPS, MAX_BITRATE_KBPS);
    Ok(EncoderChoice {
        kind,
        codec,
        max_bitrate_kbps,
        resolution: (width, height),
        fps,
    })
}

/// Состояние KVM-сессии.
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct KvmSession {
    active: bool,
    privacy_curtain: bool,
}

impl KvmSession {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn connect(&mut self) {
        self.active = true;
        self.privacy_curtain = false;
    }

    /// Отключение всегда снимает Privacy Curtain.
    pub fn disconnect(&mut self) {
        self.active = false;
        self.privacy_curtain = false;
    }

    pub fn is_active(&self) -> bool {
        self.active
    }

    /// Включить Privacy Curtain (чёрный экран ПК при активном удалённом
    /// сеансе; кадры при этом продолжают идти на Android).
    pub fn enable_privacy_curtain(&mut self) -> Result<(), ProError> {
        if !self.active {
            return Err(ProError::InvalidParam(
                "Privacy Curtain недоступен без активного KVM-сеанса".into(),
            ));
        }
        self.privacy_curtain = true;
        Ok(())
    }

    pub fn disable_privacy_curtain(&mut self) {
        self.privacy_curtain = false;
    }

    pub fn is_privacy_curtain_enabled(&self) -> bool {
        self.privacy_curtain
    }

    /// Локальный дисплей ПК затемнён (curtain активен в сеансе).
    pub fn local_display_blacked_out(&self) -> bool {
        self.active && self.privacy_curtain
    }

    /// Разрешена ли отправка кадров удалённому клиенту.
    pub fn frames_allowed(&self) -> bool {
        self.active
    }

    /// Разрешён ли удалённый ввод (сенсорный/мышь/клавиатура).
    pub fn remote_input_allowed(&self) -> bool {
        self.active
    }

    /// Безопасность: при блокировке/потере фокуса локальной сессии сеанс
    /// принудительно закрывается и curtain снимается.
    pub fn on_local_session_lock_or_focus_lost(&mut self) {
        self.disconnect();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn budget(capture: f32, encode: f32, network: f32, decode: f32, input: f32) -> LatencyBudget {
        LatencyBudget {
            capture_ms: capture,
            encode_ms: encode,
            network_ms: network,
            decode_ms: decode,
            input_ms: input,
        }
    }

    #[test]
    fn latency_budget_strictly_below_150ms() {
        assert_eq!(KVM_LATENCY_BUDGET_MS, 150.0);
        let ok = budget(10.0, 15.0, 80.0, 15.0, 20.0); // 140
        assert_eq!(ok.total_ms(), 140.0);
        let margin = evaluate_latency(&ok).unwrap();
        assert_eq!(margin.total_ms, 140.0);
        assert_eq!(margin.headroom_ms, 10.0);

        let almost = budget(10.0, 15.0, 89.9, 15.0, 20.0); // 149.9
        assert_eq!(evaluate_latency(&almost).unwrap().total_ms, 149.9);

        // Ровно 150 мс — уже превышение (строго < 150).
        let exact = budget(10.0, 15.0, 90.0, 15.0, 20.0);
        let err = evaluate_latency(&exact).unwrap_err();
        assert!(matches!(err, ProError::LatencyOverBudget { .. }));
        let over = budget(20.0, 20.0, 100.0, 20.0, 20.0); // 180
        match evaluate_latency(&over) {
            Err(ProError::LatencyOverBudget { total_ms }) => assert_eq!(total_ms, 180.0),
            other => panic!("ожидалась ошибка бюджета, получено {other:?}"),
        }
    }

    #[test]
    fn invalid_latency_components_rejected() {
        assert!(evaluate_latency(&budget(-1.0, 0.0, 0.0, 0.0, 0.0)).is_err());
        assert!(evaluate_latency(&budget(f32::NAN, 0.0, 0.0, 0.0, 0.0)).is_err());
        assert!(evaluate_latency(&budget(0.0, f32::INFINITY, 0.0, 0.0, 0.0)).is_err());
        // Нулевая задержка допустима.
        let zero = evaluate_latency(&budget(0.0, 0.0, 0.0, 0.0, 0.0)).unwrap();
        assert_eq!(zero.headroom_ms, 150.0);
    }

    #[test]
    fn encoder_choice_nvenc_mf_and_bitrate() {
        let nvenc = choose_encoder(1920, 1080, 60, true).unwrap();
        assert_eq!(nvenc.kind, EncoderKind::Nvenc);
        assert_eq!(nvenc.codec, "H.264");
        assert_eq!(nvenc.resolution, (1920, 1080));
        assert_eq!(nvenc.fps, 60);
        // 1920*1080*60*0.1/1000 = 12441.6 → 12442 кбит/с.
        assert_eq!(nvenc.max_bitrate_kbps, 12_442);

        let mf = choose_encoder(1920, 1080, 60, false).unwrap();
        assert_eq!(mf.kind, EncoderKind::MediaFoundation);
        assert_eq!(mf.codec, "H.264");
        assert_eq!(mf.max_bitrate_kbps, nvenc.max_bitrate_kbps);

        // 4K на NVENC → HEVC; 3840*2160*60*0.1/1000 = 49766.4 → 49766 кбит/с.
        let uhd = choose_encoder(3840, 2160, 60, true).unwrap();
        assert_eq!(uhd.codec, "HEVC");
        assert_eq!(uhd.max_bitrate_kbps, 49_766);
        assert!(uhd.max_bitrate_kbps <= MAX_BITRATE_KBPS);
        // 8K упирается в верхний предел 50 Мбит/с.
        let eight_k = choose_encoder(7680, 4320, 60, true).unwrap();
        assert_eq!(eight_k.max_bitrate_kbps, MAX_BITRATE_KBPS);
        // 2560×1440 на NVENC → уже HEVC.
        assert_eq!(choose_encoder(2560, 1440, 30, true).unwrap().codec, "HEVC");
        // Маленькое разрешение упирается в минимум 500 кбит/с.
        assert_eq!(
            choose_encoder(320, 240, 10, false)
                .unwrap()
                .max_bitrate_kbps,
            MIN_BITRATE_KBPS
        );

        assert!(choose_encoder(0, 1080, 60, true).is_err());
        assert!(choose_encoder(1920, 0, 60, true).is_err());
        assert!(choose_encoder(1920, 1080, 0, true).is_err());
        assert!(choose_encoder(1920, 1080, 121, true).is_err());
    }

    #[test]
    fn privacy_curtain_lifecycle() {
        let mut session = KvmSession::new();
        assert!(!session.is_active());
        assert!(!session.frames_allowed());
        assert!(!session.remote_input_allowed());
        // Без активного сеанса curtain включить нельзя.
        assert!(session.enable_privacy_curtain().is_err());

        session.connect();
        assert!(session.is_active());
        assert!(session.frames_allowed());
        assert!(session.remote_input_allowed());
        assert!(!session.local_display_blacked_out());

        session.enable_privacy_curtain().unwrap();
        assert!(session.is_privacy_curtain_enabled());
        assert!(session.local_display_blacked_out());
        // Кадры всё ещё идут на удалённый клиент (Android).
        assert!(session.frames_allowed());
        assert!(session.remote_input_allowed());

        session.disable_privacy_curtain();
        assert!(!session.local_display_blacked_out());

        // Повторное включение и отключение сеанса снимает curtain.
        session.enable_privacy_curtain().unwrap();
        session.disconnect();
        assert!(!session.is_active());
        assert!(!session.is_privacy_curtain_enabled());
        assert!(!session.local_display_blacked_out());
        assert!(!session.frames_allowed());
    }

    #[test]
    fn local_lock_or_focus_loss_ends_session() {
        let mut session = KvmSession::new();
        session.connect();
        session.enable_privacy_curtain().unwrap();
        session.on_local_session_lock_or_focus_lost();
        assert!(!session.is_active());
        assert!(!session.is_privacy_curtain_enabled());
        assert!(!session.local_display_blacked_out());
        assert!(!session.frames_allowed());
    }
}
