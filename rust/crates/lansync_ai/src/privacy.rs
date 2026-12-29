//! Privacy Gate: уровни приватности, белый список директорий, запрет
//! облака/ботов для `STRICT_LOCAL`, маскирование PII, очистка EXIF/GPS/XMP.

use std::borrow::Cow;
use std::collections::BTreeMap;
use std::path::{Component, Path, PathBuf};
use std::sync::OnceLock;

use regex::{Captures, Regex};
use serde::{Deserialize, Serialize};

use crate::AiError;

/// Замена для замаскированных PII.
pub const PII_MASK: &str = "[MASKED]";
/// Максимальная сторона изображения при отправке в облако (SANITIZED_CLOUD).
pub const SANITIZED_MAX_IMAGE_PX: u32 = 1024;
/// Префикс XMP-пакета в JPEG APP1.
const XMP_JPEG_PREFIX: &[u8] = b"http://ns.adobe.com/xap/1.0/\0";
/// Префикс EXIF в JPEG APP1.
const EXIF_PREFIX: &[u8] = b"Exif\0\0";
const PNG_SIGNATURE: &[u8; 8] = b"\x89PNG\r\n\x1a\n";

/// Уровень приватности обработки.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "SCREAMING_SNAKE_CASE")]
pub enum PrivacyLevel {
    /// Только локальная обработка; облако и Telegram-боты запрещены.
    StrictLocal,
    /// Облако разрешено только после санитизации (PII → `[MASKED]`, без
    /// метаданных, ресайз до 1024px).
    SanitizedCloud,
    /// Полный облачный доступ (только по явному действию пользователя).
    FullCloud,
}

impl PrivacyLevel {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::StrictLocal => "STRICT_LOCAL",
            Self::SanitizedCloud => "SANITIZED_CLOUD",
            Self::FullCloud => "FULL_CLOUD",
        }
    }

    /// Разрешены ли удалённые (облако/бот) назначения для этого уровня.
    pub fn allows_remote(self) -> bool {
        !matches!(self, Self::StrictLocal)
    }
}

/// Назначение обработки.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum Destination {
    Local,
    Cloud,
    TelegramBot,
}

impl Destination {
    pub fn is_remote(self) -> bool {
        !matches!(self, Self::Local)
    }

    pub fn is_bot(self) -> bool {
        matches!(self, Self::TelegramBot)
    }
}

/// Решение Privacy Gate по конкретному запросу.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PrivacyDecision {
    pub level: PrivacyLevel,
    pub destination: Destination,
    /// Требуется ли детерминированная санитизация (PII/EXIF/ресайз).
    pub requires_sanitization: bool,
    /// Максимальная сторона изображения после ресайза (1024 для облака).
    pub resize_max_px: Option<u32>,
}

/// Лексическая нормализация пути (убирает `.` и лишние сепараторы).
fn normalize_path(path: &Path) -> PathBuf {
    let mut out = PathBuf::new();
    for component in path.components() {
        match component {
            Component::CurDir => {}
            other => out.push(other.as_os_str()),
        }
    }
    out
}

/// `path` находится внутри `dir` (или равен ему).
fn is_within(path: &Path, dir: &Path) -> bool {
    path == dir || path.starts_with(dir)
}

/// Privacy Gate с белым списком, строгими каталогами и точечными override.
#[derive(Debug, Clone, Default)]
pub struct PrivacyGate {
    allowed_dirs: Vec<PathBuf>,
    strict_dirs: Vec<PathBuf>,
    overrides: BTreeMap<PathBuf, PrivacyLevel>,
}

impl PrivacyGate {
    /// Создать шлюз. `allowed_dirs` — белый список для `SANITIZED_CLOUD`;
    /// `strict_dirs` — каталоги, всегда `STRICT_LOCAL` (например,
    /// «Документы», «Личное», «Семья»).
    pub fn new(
        allowed_dirs: impl IntoIterator<Item = PathBuf>,
        strict_dirs: impl IntoIterator<Item = PathBuf>,
    ) -> Self {
        Self {
            allowed_dirs: allowed_dirs
                .into_iter()
                .map(|p| normalize_path(&p))
                .collect(),
            strict_dirs: strict_dirs
                .into_iter()
                .map(|p| normalize_path(&p))
                .collect(),
            overrides: BTreeMap::new(),
        }
    }

    /// Standalone-конфигурация по умолчанию: строгие каталоги
    /// `Документы/Личное/Семья`, белый список — `Фото`.
    pub fn standalone(root: &Path) -> Self {
        let root = normalize_path(root);
        let strict = ["Документы", "Личное", "Семья"].map(|name| root.join(name));
        let allowed = [root.join("Фото")];
        Self::new(allowed, strict)
    }

    /// Точечный override уровня для каталога (имеет наивысший приоритет).
    pub fn with_override(mut self, dir: impl Into<PathBuf>, level: PrivacyLevel) -> Self {
        self.overrides.insert(normalize_path(&dir.into()), level);
        self
    }

    pub fn allowed_dirs(&self) -> &[PathBuf] {
        &self.allowed_dirs
    }

    pub fn strict_dirs(&self) -> &[PathBuf] {
        &self.strict_dirs
    }

    /// Классифицировать путь (fail-closed: вне белого списка → STRICT_LOCAL).
    ///
    /// Приоритет: самый длинный override → самый длинный strict-каталог →
    /// самый длинный разрешённый каталог → `STRICT_LOCAL`.
    pub fn classify(&self, path: &Path) -> PrivacyLevel {
        let path = normalize_path(path);
        let mut best_override: Option<(usize, PrivacyLevel)> = None;
        for (dir, level) in &self.overrides {
            if is_within(&path, dir) {
                let len = dir.as_os_str().len();
                if best_override.is_none_or(|(best, _)| len > best) {
                    best_override = Some((len, *level));
                }
            }
        }
        if let Some((_, level)) = best_override {
            return level;
        }
        for dir in &self.strict_dirs {
            if is_within(&path, dir) {
                return PrivacyLevel::StrictLocal;
            }
        }
        for dir in &self.allowed_dirs {
            if is_within(&path, dir) {
                return PrivacyLevel::SanitizedCloud;
            }
        }
        PrivacyLevel::StrictLocal
    }

    /// Разрешить/запретить запрос к назначению.
    ///
    /// `STRICT_LOCAL` + облако/бот → ошибка `PrivacyBlocked`.
    /// `SANITIZED_CLOUD` + облако/бот → только с санитизацией и ресайзом 1024.
    /// `FULL_CLOUD` → без обязательной санитизации.
    pub fn authorize(
        &self,
        path: &Path,
        destination: Destination,
    ) -> Result<PrivacyDecision, AiError> {
        let level = self.classify(path);
        if level == PrivacyLevel::StrictLocal && destination.is_remote() {
            return Err(AiError::PrivacyBlocked { level, destination });
        }
        let requires_sanitization =
            destination.is_remote() && level == PrivacyLevel::SanitizedCloud;
        let resize_max_px = if requires_sanitization {
            Some(SANITIZED_MAX_IMAGE_PX)
        } else {
            None
        };
        Ok(PrivacyDecision {
            level,
            destination,
            requires_sanitization,
            resize_max_px,
        })
    }
}

// --- PII masking ---------------------------------------------------------

fn regex_email() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?i)[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}").expect("статический regex email")
    })
}

fn regex_card() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"\b(?:\d[ -]?){12,18}\d\b").expect("статический regex card"))
}

fn regex_passport() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"\b\d{4}\s\d{6}\b").expect("статический regex passport"))
}

fn regex_snils() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"\b\d{3}-\d{3}-\d{3}\s\d{2}\b").expect("статический regex snils"))
}

fn regex_inn() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| Regex::new(r"\b(?:\d{12}|\d{10})\b").expect("статический regex inn"))
}

fn regex_phone() -> &'static Regex {
    static RE: OnceLock<Regex> = OnceLock::new();
    RE.get_or_init(|| {
        Regex::new(r"(?:\+7|\b8)[\s\-]?\(?\d{3}\)?[\s\-]?\d{3}[\s\-]?\d{2}[\s\-]?\d{2}\b")
            .expect("статический regex phone")
    })
}

fn digits_only(s: &str) -> String {
    s.chars().filter(|c| c.is_ascii_digit()).collect()
}

/// Проверка номера банковской карты по алгоритму Луна (13–19 цифр).
pub fn luhn_valid(digits: &str) -> bool {
    if !(13..=19).contains(&digits.len()) || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return false;
    }
    let mut sum = 0u32;
    let mut double = false;
    for b in digits.bytes().rev() {
        let mut d = u32::from(b - b'0');
        if double {
            d *= 2;
            if d > 9 {
                d -= 9;
            }
        }
        sum += d;
        double = !double;
    }
    sum % 10 == 0
}

/// Проверка контрольной суммы СНИЛС (11 цифр: 9 основных + 2 контрольных).
pub fn snils_valid(digits: &str) -> bool {
    if digits.len() != 11 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return false;
    }
    let d: Vec<u32> = digits.bytes().map(|b| u32::from(b - b'0')).collect();
    let sum: u32 = d[..9]
        .iter()
        .enumerate()
        .map(|(i, digit)| digit * (9 - i as u32))
        .sum();
    let mut check = sum % 101;
    if check == 100 {
        check = 0;
    }
    let actual = d[9] * 10 + d[10];
    check == actual
}

/// Проверка контрольной суммы ИНН (10 или 12 цифр).
pub fn valid_inn(digits: &str) -> bool {
    if !digits.bytes().all(|b| b.is_ascii_digit()) {
        return false;
    }
    let d: Vec<u32> = digits.bytes().map(|b| u32::from(b - b'0')).collect();
    const W10: [u32; 9] = [2, 4, 10, 3, 5, 9, 4, 6, 8];
    const W11: [u32; 10] = [7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    const W12: [u32; 11] = [3, 7, 2, 4, 10, 3, 5, 9, 4, 6, 8];
    match d.len() {
        10 => {
            let sum: u32 = d[..9].iter().zip(W10.iter()).map(|(a, b)| a * b).sum();
            (sum % 11 % 10) == d[9]
        }
        12 => {
            let sum11: u32 = d[..10].iter().zip(W11.iter()).map(|(a, b)| a * b).sum();
            let sum12: u32 = d[..11].iter().zip(W12.iter()).map(|(a, b)| a * b).sum();
            (sum11 % 11 % 10) == d[10] && (sum12 % 11 % 10) == d[11]
        }
        _ => false,
    }
}

fn replace_with_mask(
    input: &str,
    regex: &Regex,
    matcher: impl Fn(&str) -> bool,
    count: &mut usize,
) -> String {
    regex
        .replace_all(input, |caps: &Captures<'_>| -> String {
            let matched = caps.get(0).map(|m| m.as_str()).unwrap_or_default();
            if matcher(matched) {
                *count += 1;
                PII_MASK.to_string()
            } else {
                matched.to_string()
            }
        })
        .into_owned()
}

/// Детерминированное маскирование PII в тексте с подсчётом замен.
///
/// Порядок: email → банковские карты (Luhn) → паспорт РФ (`1234 567890`) →
/// СНИЛС (чексумма) → ИНН (чексумма 10/12) → телефоны (`+7`/`8`).
/// Невалидные номера (не прошедшие Luhn/чексумму) не маскируются.
pub fn mask_pii_with_count(text: &str) -> (String, usize) {
    let mut count = 0usize;
    let mut out: Cow<'_, str> = Cow::Borrowed(text);

    out = Cow::Owned(replace_with_mask(&out, regex_email(), |_| true, &mut count));
    out = Cow::Owned(replace_with_mask(
        &out,
        regex_card(),
        |m| luhn_valid(&digits_only(m)),
        &mut count,
    ));
    out = Cow::Owned(replace_with_mask(
        &out,
        regex_passport(),
        |_| true,
        &mut count,
    ));
    out = Cow::Owned(replace_with_mask(
        &out,
        regex_snils(),
        |m| snils_valid(&digits_only(m)),
        &mut count,
    ));
    out = Cow::Owned(replace_with_mask(
        &out,
        regex_inn(),
        |m| valid_inn(&digits_only(m)),
        &mut count,
    ));
    out = Cow::Owned(replace_with_mask(&out, regex_phone(), |_| true, &mut count));
    (out.into_owned(), count)
}

/// Замаскировать PII в тексте (→ `[MASKED]`).
pub fn mask_pii(text: &str) -> String {
    mask_pii_with_count(text).0
}

// --- EXIF/GPS/XMP --------------------------------------------------------

/// Найденный тип метаданных.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash)]
pub enum MetadataMarker {
    Exif,
    Xmp,
    Iptc,
    Comment,
    PngExif,
    PngXmp,
}

fn push_unique(markers: &mut Vec<MetadataMarker>, marker: MetadataMarker) {
    if !markers.contains(&marker) {
        markers.push(marker);
    }
}

/// Найти метаданные EXIF/XMP/IPTC/GPS в JPEG/PNG (и запасной скан маркеров
/// в произвольных байтах).
pub fn find_metadata_markers(bytes: &[u8]) -> Vec<MetadataMarker> {
    let mut markers = Vec::new();
    if bytes.len() >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
        scan_jpeg_markers(bytes, &mut markers);
    } else if bytes.starts_with(PNG_SIGNATURE) {
        scan_png_markers(bytes, &mut markers);
    }
    // Запасной скан сырых маркеров (работает и для повреждённых контейнеров).
    if bytes.windows(EXIF_PREFIX.len()).any(|w| w == EXIF_PREFIX) {
        push_unique(&mut markers, MetadataMarker::Exif);
    }
    if bytes
        .windows(XMP_JPEG_PREFIX.len() - 1)
        .any(|w| w == &XMP_JPEG_PREFIX[..XMP_JPEG_PREFIX.len() - 1])
        || bytes.windows(10).any(|w| w == b"<x:xmpmeta")
    {
        push_unique(&mut markers, MetadataMarker::Xmp);
    }
    markers
}

/// Есть ли в файле чувствительные метаданные (EXIF/XMP/GPS/IPTC/COM).
pub fn contains_sensitive_metadata(bytes: &[u8]) -> bool {
    !find_metadata_markers(bytes).is_empty()
}

fn scan_jpeg_markers(bytes: &[u8], markers: &mut Vec<MetadataMarker>) {
    let mut i = 2usize;
    while i + 1 < bytes.len() {
        if bytes[i] != 0xFF {
            break;
        }
        while i < bytes.len() && bytes[i] == 0xFF {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        let marker = bytes[i];
        i += 1;
        match marker {
            0xD9 => break,                  // EOI
            0xDA => break,                  // SOS — дальше сжатые данные
            0x01 | 0xD0..=0xD8 => continue, // маркеры без длины
            _ => {}
        }
        if i + 2 > bytes.len() {
            break;
        }
        let len = usize::from(u16::from_be_bytes([bytes[i], bytes[i + 1]]));
        if len < 2 || i + len > bytes.len() {
            break;
        }
        let payload = &bytes[i + 2..i + len];
        match marker {
            0xE1 => {
                if payload.starts_with(EXIF_PREFIX) {
                    push_unique(markers, MetadataMarker::Exif);
                } else if payload.starts_with(XMP_JPEG_PREFIX)
                    || payload.starts_with(b"http://ns.adobe.com/xmp/extension/\0")
                {
                    push_unique(markers, MetadataMarker::Xmp);
                }
            }
            0xED => push_unique(markers, MetadataMarker::Iptc),
            0xFE => push_unique(markers, MetadataMarker::Comment),
            _ => {}
        }
        i += len;
    }
}

fn scan_png_markers(bytes: &[u8], markers: &mut Vec<MetadataMarker>) {
    let mut i = 8usize;
    while i + 12 <= bytes.len() {
        let len = u32::from_be_bytes([bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]]) as usize;
        if i + 12 + len > bytes.len() {
            break;
        }
        let chunk_type = &bytes[i + 4..i + 8];
        let data = &bytes[i + 8..i + 8 + len];
        match chunk_type {
            b"eXIf" => push_unique(markers, MetadataMarker::PngExif),
            b"iTXt" | b"tEXt" | b"zTXt" if data.windows(17).any(|w| w == b"XML:com.adobe.xmp") => {
                push_unique(markers, MetadataMarker::PngXmp);
            }
            _ => {}
        }
        i += 12 + len;
    }
}

fn strip_jpeg(bytes: &[u8]) -> Result<Vec<u8>, AiError> {
    if bytes.len() < 4 || bytes[0] != 0xFF || bytes[1] != 0xD8 {
        return Err(AiError::Metadata("нет SOI JPEG".into()));
    }
    let mut out = Vec::with_capacity(bytes.len());
    out.extend_from_slice(&[0xFF, 0xD8]);
    let mut i = 2usize;
    loop {
        if i >= bytes.len() {
            return Err(AiError::Metadata("JPEG без SOS/EOI".into()));
        }
        if bytes[i] != 0xFF {
            return Err(AiError::Metadata("ожидался маркер JPEG".into()));
        }
        while i < bytes.len() && bytes[i] == 0xFF {
            i += 1;
        }
        if i >= bytes.len() {
            return Err(AiError::Metadata("обрыв маркера JPEG".into()));
        }
        let marker = bytes[i];
        i += 1;
        match marker {
            0xD9 => {
                out.extend_from_slice(&[0xFF, 0xD9]);
                break;
            }
            0xDA => {
                // SOS: сохраняем заголовок скана и все сжатые данные до конца.
                out.extend_from_slice(&[0xFF, 0xDA]);
                out.extend_from_slice(&bytes[i..]);
                break;
            }
            0x01 | 0xD0..=0xD8 => {
                out.extend_from_slice(&[0xFF, marker]);
            }
            _ => {
                if i + 2 > bytes.len() {
                    return Err(AiError::Metadata("обрыв сегмента JPEG".into()));
                }
                let len = usize::from(u16::from_be_bytes([bytes[i], bytes[i + 1]]));
                if len < 2 || i + len > bytes.len() {
                    return Err(AiError::Metadata("некорректная длина сегмента JPEG".into()));
                }
                let strip = matches!(marker, 0xE1 | 0xED | 0xFE);
                if !strip {
                    out.extend_from_slice(&[0xFF, marker]);
                    out.extend_from_slice(&bytes[i..i + len]);
                }
                i += len;
            }
        }
    }
    Ok(out)
}

fn strip_png(bytes: &[u8]) -> Result<Vec<u8>, AiError> {
    if !bytes.starts_with(PNG_SIGNATURE) {
        return Err(AiError::Metadata("неверная сигнатура PNG".into()));
    }
    let mut out = Vec::with_capacity(bytes.len());
    out.extend_from_slice(PNG_SIGNATURE);
    let mut i = 8usize;
    let mut saw_iend = false;
    while i + 12 <= bytes.len() {
        let len = u32::from_be_bytes([bytes[i], bytes[i + 1], bytes[i + 2], bytes[i + 3]]) as usize;
        if i + 12 + len > bytes.len() {
            return Err(AiError::Metadata("обрыв чанка PNG".into()));
        }
        let chunk_type = &bytes[i + 4..i + 8];
        let data = &bytes[i + 8..i + 8 + len];
        let strip = match chunk_type {
            b"eXIf" => true,
            b"iTXt" | b"tEXt" | b"zTXt" => data.windows(17).any(|w| w == b"XML:com.adobe.xmp"),
            _ => false,
        };
        if !strip {
            out.extend_from_slice(&bytes[i..i + 12 + len]);
        }
        if chunk_type == b"IEND" {
            saw_iend = true;
        }
        i += 12 + len;
    }
    if !saw_iend {
        return Err(AiError::Metadata("PNG без IEND".into()));
    }
    Ok(out)
}

/// Удалить EXIF/XMP/IPTC/COM метаданные из JPEG/PNG без перекодирования
/// пикселей.
pub fn strip_metadata(bytes: &[u8]) -> Result<Vec<u8>, AiError> {
    if bytes.len() >= 2 && bytes[0] == 0xFF && bytes[1] == 0xD8 {
        strip_jpeg(bytes)
    } else if bytes.starts_with(PNG_SIGNATURE) {
        strip_png(bytes)
    } else {
        Err(AiError::UnsupportedImage)
    }
}

/// План ресайза изображения для `SANITIZED_CLOUD`: максимум 1024px по
/// длинной стороне, без апскейла.
pub fn sanitize_image_plan(width: u32, height: u32) -> Result<(u32, u32), AiError> {
    lansync_vision::thumbnail_dimensions(width, height, SANITIZED_MAX_IMAGE_PX)
        .map_err(|e| AiError::InvalidInput(e.to_string()))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn png_chunk(kind: &[u8; 4], data: &[u8]) -> Vec<u8> {
        let mut chunk = Vec::new();
        chunk.extend_from_slice(&(data.len() as u32).to_be_bytes());
        chunk.extend_from_slice(kind);
        chunk.extend_from_slice(data);
        chunk.extend_from_slice(&[0u8; 4]); // CRC (парсер не проверяет)
        chunk
    }

    fn sample_jpeg() -> Vec<u8> {
        let mut jpg = vec![0xFF, 0xD8];
        // APP1 EXIF с GPS-подстрокой.
        let mut exif = EXIF_PREFIX.to_vec();
        exif.extend_from_slice(b"GPSLatitude=55.75;Make=Test");
        jpg.extend_from_slice(&[0xFF, 0xE1]);
        jpg.extend_from_slice(&((exif.len() + 2) as u16).to_be_bytes());
        jpg.extend_from_slice(&exif);
        // APP0 JFIF — должен остаться.
        let app0 = b"JFIF\0\x01\x01";
        jpg.extend_from_slice(&[0xFF, 0xE0]);
        jpg.extend_from_slice(&((app0.len() + 2) as u16).to_be_bytes());
        jpg.extend_from_slice(app0);
        // APP1 XMP.
        let mut xmp = b"http://ns.adobe.com/xap/1.0/\0".to_vec();
        xmp.extend_from_slice(b"<x:xmpmeta>secret-gps</x:xmpmeta>");
        jpg.extend_from_slice(&[0xFF, 0xE1]);
        jpg.extend_from_slice(&((xmp.len() + 2) as u16).to_be_bytes());
        jpg.extend_from_slice(&xmp);
        // COM.
        let com = b"comment metadata";
        jpg.extend_from_slice(&[0xFF, 0xFE]);
        jpg.extend_from_slice(&((com.len() + 2) as u16).to_be_bytes());
        jpg.extend_from_slice(com);
        // SOS + «сжатые данные» + EOI.
        jpg.extend_from_slice(&[0xFF, 0xDA, 0x00, 0x08, 1, 2, 3, 4, 5, 6]);
        jpg.extend_from_slice(&[0x12, 0x34, 0x56, 0x78]);
        jpg.extend_from_slice(&[0xFF, 0xD9]);
        jpg
    }

    fn sample_png() -> Vec<u8> {
        let mut png = PNG_SIGNATURE.to_vec();
        png.extend_from_slice(&png_chunk(b"IHDR", &[0u8; 13]));
        png.extend_from_slice(&png_chunk(b"eXIf", b"EXIFDATA"));
        png.extend_from_slice(&png_chunk(b"iTXt", b"XML:com.adobe.xmp\0<xml>gps</xml>"));
        png.extend_from_slice(&png_chunk(b"IDAT", b"pixel-data"));
        png.extend_from_slice(&png_chunk(b"IEND", b""));
        png
    }

    #[test]
    fn strict_local_blocks_cloud_and_bots() {
        let root = Path::new("/data");
        let gate = PrivacyGate::standalone(root);
        let sensitive = root.join("Документы").join("паспорт.jpg");
        assert_eq!(gate.classify(&sensitive), PrivacyLevel::StrictLocal);
        assert!(gate.authorize(&sensitive, Destination::Local).is_ok());
        let err = gate.authorize(&sensitive, Destination::Cloud).unwrap_err();
        assert_eq!(
            err,
            AiError::PrivacyBlocked {
                level: PrivacyLevel::StrictLocal,
                destination: Destination::Cloud
            }
        );
        let err = gate
            .authorize(&sensitive, Destination::TelegramBot)
            .unwrap_err();
        assert!(matches!(
            err,
            AiError::PrivacyBlocked {
                destination: Destination::TelegramBot,
                ..
            }
        ));

        // Вне белого списка — fail-closed STRICT_LOCAL.
        let unknown = root.join("Temp").join("file.jpg");
        assert_eq!(gate.classify(&unknown), PrivacyLevel::StrictLocal);
        assert!(gate.authorize(&unknown, Destination::Cloud).is_err());
        assert!(!PrivacyLevel::StrictLocal.allows_remote());
    }

    #[test]
    fn sanitized_cloud_and_full_cloud_decisions() {
        let root = Path::new("/data");
        let gate = PrivacyGate::standalone(root)
            .with_override(root.join("Фото").join("Дог"), PrivacyLevel::FullCloud)
            .with_override(
                root.join("Семья").join("Общее"),
                PrivacyLevel::SanitizedCloud,
            );
        let photo = root.join("Фото").join("IMG_1.jpg");
        assert_eq!(gate.classify(&photo), PrivacyLevel::SanitizedCloud);
        let decision = gate.authorize(&photo, Destination::Cloud).unwrap();
        assert!(decision.requires_sanitization);
        assert_eq!(decision.resize_max_px, Some(1024));
        // Локально санитизация не требуется.
        let local = gate.authorize(&photo, Destination::Local).unwrap();
        assert!(!local.requires_sanitization);
        assert_eq!(local.resize_max_px, None);
        // Telegram-бот для SANITIZED_CLOUD разрешён только с санитизацией.
        let bot = gate.authorize(&photo, Destination::TelegramBot).unwrap();
        assert!(bot.requires_sanitization);

        // Override FullCloud на подкаталоге.
        let dog = root.join("Фото").join("Дог").join("rex.jpg");
        assert_eq!(gate.classify(&dog), PrivacyLevel::FullCloud);
        let full = gate.authorize(&dog, Destination::Cloud).unwrap();
        assert!(!full.requires_sanitization);
        assert_eq!(full.resize_max_px, None);

        // Override SanitizedCloud внутри строгого каталога.
        let family = root.join("Семья").join("Общее").join("pic.jpg");
        assert_eq!(gate.classify(&family), PrivacyLevel::SanitizedCloud);
        let strict_child = root.join("Семья").join("Личное").join("x.jpg");
        assert_eq!(gate.classify(&strict_child), PrivacyLevel::StrictLocal);

        assert_eq!(PrivacyLevel::SanitizedCloud.as_str(), "SANITIZED_CLOUD");
        assert!(PrivacyLevel::FullCloud.allows_remote());
        assert!(!Destination::Local.is_remote());
        assert!(Destination::TelegramBot.is_bot());
    }

    #[test]
    fn gate_normalizes_dot_segments_and_lists_dirs() {
        let root = Path::new("/data");
        let gate = PrivacyGate::new(vec![root.join("Фото")], vec![root.join("Документы")]);
        assert_eq!(gate.allowed_dirs().len(), 1);
        assert_eq!(gate.strict_dirs().len(), 1);
        assert_eq!(
            gate.classify(Path::new("/data/Фото/./sub/../sub/a.jpg")),
            PrivacyLevel::SanitizedCloud
        );
        // Похожий префикс не считается вложенностью.
        assert_eq!(
            gate.classify(Path::new("/data/Фотографии/a.jpg")),
            PrivacyLevel::StrictLocal
        );
    }

    #[test]
    fn mask_passport_card_phone_email() {
        let text = "Паспорт 1234 567890, карта 4111 1111 1111 1111, тел +7 (999) 123-45-67, почта ivan.petrov@example.com";
        let masked = mask_pii(text);
        assert!(!masked.contains("1234 567890"));
        assert!(!masked.contains("4111"));
        assert!(!masked.contains("999"));
        assert!(!masked.contains("ivan.petrov"));
        assert_eq!(masked.matches(PII_MASK).count(), 4, "masked={masked}");

        // Различные форматы телефона.
        for phone in [
            "89991234567",
            "8-999-123-45-67",
            "8 (999) 123-45-67",
            "+79991234567",
        ] {
            let out = mask_pii(&format!("звонить {phone} срочно"));
            assert_eq!(out, format!("звонить {PII_MASK} срочно"), "phone={phone}");
        }
    }

    #[test]
    fn mask_snils_and_inn_with_checksum() {
        // Валидные СНИЛС/ИНН.
        assert!(snils_valid("11223344595"));
        assert!(!snils_valid("11223344596"));
        assert!(valid_inn("7707083893"));
        assert!(!valid_inn("7707083894"));
        assert!(valid_inn("500100732259"));
        assert!(!valid_inn("500100732258"));

        let text = "СНИЛС 112-233-445 95, ИНН 7707083893 и 500100732259";
        let (masked, count) = mask_pii_with_count(text);
        assert_eq!(count, 3, "masked={masked}");
        assert!(!masked.contains("112-233"));
        assert!(!masked.contains("7707083893"));
        assert!(!masked.contains("500100732259"));

        // Невалидные номера остаются как есть.
        let invalid = "СНИЛС 112-233-445 96, ИНН 7707083894 и 500100732258";
        let (same, count) = mask_pii_with_count(invalid);
        assert_eq!(count, 0);
        assert_eq!(same, invalid);
    }

    #[test]
    fn luhn_and_card_validation() {
        assert!(luhn_valid("4111111111111111"));
        assert!(luhn_valid("378282246310005"));
        assert!(luhn_valid("5500000000000004"));
        assert!(!luhn_valid("4111111111111112"));
        assert!(!luhn_valid("1234"));
        assert!(!luhn_valid("4111-1111-1111-1111"));
        // Невалидная по Луну карта не маскируется, валидная — маскируется.
        let (out, count) = mask_pii_with_count("карта 4111 1111 1111 1112 и 4111 1111 1111 1111");
        assert_eq!(count, 1);
        assert!(out.contains("4111 1111 1111 1112"));
        assert!(out.contains(&format!("и {PII_MASK}")));
    }

    #[test]
    fn ordinary_numbers_are_not_masked_and_idempotent() {
        let text = "Заказ 123456 от 2026-12-30, сумма 15000 руб, 12 штук, 123-456-789 00";
        let masked = mask_pii(text);
        assert_eq!(masked, text);
        // Повторное маскирование ничего не меняет.
        let once = mask_pii("Паспорт 1234 567890 и почта a@b.ru");
        assert_eq!(mask_pii(&once), once);
        assert!(mask_pii("").is_empty());
        assert!(mask_pii("просто текст без PII").eq("просто текст без PII"));
    }

    #[test]
    fn jpeg_metadata_detection_and_stripping() {
        let jpg = sample_jpeg();
        assert!(contains_sensitive_metadata(&jpg));
        let markers = find_metadata_markers(&jpg);
        assert!(markers.contains(&MetadataMarker::Exif));
        assert!(markers.contains(&MetadataMarker::Xmp));
        assert!(markers.contains(&MetadataMarker::Comment));
        // GPS-строка присутствует только в метаданных.
        assert!(jpg.windows(10).any(|w| w == b"GPSLatitud"));

        let clean = strip_metadata(&jpg).expect("strip jpeg");
        assert!(!contains_sensitive_metadata(&clean), "маркеры остались");
        assert!(!clean.windows(3).any(|w| w == b"GPS"));
        // APP0 JFIF и данные скана сохранены без перекодирования.
        assert!(clean.windows(4).any(|w| w == b"JFIF"));
        assert!(clean.windows(4).any(|w| w == [0x12, 0x34, 0x56, 0x78]));
        assert_eq!(&clean[..2], &[0xFF, 0xD8]);
        assert_eq!(&clean[clean.len() - 2..], &[0xFF, 0xD9]);
        // Повторная очистка идемпотентна.
        assert_eq!(strip_metadata(&clean).unwrap(), clean);
    }

    #[test]
    fn png_metadata_detection_and_stripping() {
        let png = sample_png();
        let markers = find_metadata_markers(&png);
        assert!(markers.contains(&MetadataMarker::PngExif));
        assert!(markers.contains(&MetadataMarker::PngXmp));
        let clean = strip_metadata(&png).unwrap();
        assert!(!contains_sensitive_metadata(&clean));
        assert!(!clean.windows(5).any(|w| w == b"eXIf\0"));
        assert!(!clean.windows(8).any(|w| w == b"EXIFDATA"));
        // IDAT-пиксели сохранены без перекодирования.
        assert!(clean.windows(10).any(|w| w == b"pixel-data"));
        assert!(clean.windows(4).any(|w| w == b"IEND"));
        assert_eq!(&clean[..8], PNG_SIGNATURE);
    }

    #[test]
    fn metadata_errors_and_raw_scan() {
        assert!(contains_sensitive_metadata(b"plain text Exif\0\0data"));
        assert!(contains_sensitive_metadata(b"<x:xmpmeta>hello</x:xmpmeta>"));
        assert!(!contains_sensitive_metadata(b"just some clean bytes"));
        assert!(matches!(
            strip_metadata(b"not an image"),
            Err(AiError::UnsupportedImage)
        ));
        // Обрезанный JPEG без SOS.
        assert!(matches!(
            strip_metadata(&[0xFF, 0xD8, 0xFF, 0xE1]),
            Err(AiError::Metadata(_))
        ));
        // Обрезанный PNG без IEND.
        let mut truncated = PNG_SIGNATURE.to_vec();
        truncated.extend_from_slice(&png_chunk(b"IHDR", &[0u8; 13]));
        assert!(matches!(
            strip_metadata(&truncated),
            Err(AiError::Metadata(_))
        ));
    }

    #[test]
    fn sanitize_image_plan_resizes_to_1024_without_upscale() {
        assert_eq!(sanitize_image_plan(4000, 3000).unwrap(), (1024, 768));
        assert_eq!(sanitize_image_plan(3000, 4000).unwrap(), (768, 1024));
        assert_eq!(sanitize_image_plan(800, 600).unwrap(), (800, 600));
        assert_eq!(sanitize_image_plan(1024, 1024).unwrap(), (1024, 1024));
        assert!(sanitize_image_plan(0, 10).is_err());
    }
}
