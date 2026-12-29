//! Конвейер приёма файлов: `.sync-tmp` → проверка BLAKE3 → атомарный rename
//! в `/YYYY/MM/DD/<hash>.<ext>`, `.conflict-copy` при коллизиях/изменении
//! метаданных, безопасная валидация путей и расширений.

use std::path::{Path, PathBuf};

use crate::NetError;

/// Каталог временных загрузок внутри корня синхронизации.
pub const SYNC_TMP_DIR: &str = ".sync-tmp";
/// Маркер конфликтной копии в имени файла.
pub const CONFLICT_MARKER: &str = "conflict-copy";
/// Максимальная длина расширения.
pub const MAX_EXTENSION_LEN: usize = 16;

/// Календарная дата UTC для раскладки `/YYYY/MM/DD/`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DateParts {
    pub year: i32,
    pub month: u8,
    pub day: u8,
}

impl DateParts {
    /// Создать и провалидировать дату (1970..=9999, корректный день месяца).
    pub fn new(year: i32, month: u8, day: u8) -> Result<Self, NetError> {
        if !(1970..=9999).contains(&year) {
            return Err(NetError::InvalidDate(format!("год {year} вне 1970..=9999")));
        }
        if !(1..=12).contains(&month) {
            return Err(NetError::InvalidDate(format!("месяц {month} вне 1..=12")));
        }
        let max_day = days_in_month(year, month);
        if day == 0 || day > max_day {
            return Err(NetError::InvalidDate(format!(
                "день {day} недопустим для {year:04}-{month:02}"
            )));
        }
        Ok(Self { year, month, day })
    }
}

fn is_leap_year(year: i32) -> bool {
    (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
}

fn days_in_month(year: i32, month: u8) -> u8 {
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

/// Нормализовать и проверить расширение (без ведущей точки).
///
/// Пустая строка допустима и означает «без расширения». Допускаются только
/// ASCII-буквы/цифры длиной до 16; результат в нижнем регистре.
pub fn normalize_extension(extension: &str) -> Result<String, NetError> {
    let trimmed = extension.strip_prefix('.').unwrap_or(extension).trim();
    if trimmed.is_empty() {
        return Ok(String::new());
    }
    if trimmed.len() > MAX_EXTENSION_LEN {
        return Err(NetError::InvalidExtension(format!(
            "длина {} больше {MAX_EXTENSION_LEN}",
            trimmed.len()
        )));
    }
    if !trimmed.bytes().all(|b| b.is_ascii_alphanumeric()) {
        return Err(NetError::InvalidExtension(extension.to_string()));
    }
    Ok(trimmed.to_ascii_lowercase())
}

/// Проверить расширение: непустое, нормализованное.
pub fn validate_extension(extension: &str) -> Result<String, NetError> {
    let normalized = normalize_extension(extension)?;
    if normalized.is_empty() {
        return Err(NetError::InvalidExtension("пустое расширение".to_string()));
    }
    Ok(normalized)
}

/// Проверить 64-символьный hex BLAKE3 и вернуть нижний регистр.
pub fn validate_content_hash(hash_hex: &str) -> Result<String, NetError> {
    if hash_hex.len() != 64 || !hash_hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(NetError::InvalidHash(hash_hex.to_string()));
    }
    Ok(hash_hex.to_ascii_lowercase())
}

fn is_reserved_windows_name(component: &str) -> bool {
    let stem = component
        .split('.')
        .next()
        .unwrap_or(component)
        .trim_end_matches(' ')
        .to_ascii_uppercase();
    matches!(stem.as_str(), "CON" | "PRN" | "AUX" | "NUL")
        || (stem.len() == 4
            && (stem.starts_with("COM") || stem.starts_with("LPT"))
            && stem.as_bytes()[3].is_ascii_digit()
            && stem.as_bytes()[3] != b'0')
}

fn validate_component(component: &str, original: &str) -> Result<(), NetError> {
    if component.is_empty() {
        return Err(NetError::InvalidPath(original.to_string()));
    }
    if component == "." || component == ".." {
        return Err(NetError::InvalidPath(original.to_string()));
    }
    if component
        .chars()
        .any(|c| c.is_control() || matches!(c, ':' | '<' | '>' | '"' | '|' | '?' | '*'))
    {
        return Err(NetError::InvalidPath(original.to_string()));
    }
    if component.ends_with(' ') || component.ends_with('.') {
        return Err(NetError::InvalidPath(original.to_string()));
    }
    if is_reserved_windows_name(component) {
        return Err(NetError::InvalidPath(original.to_string()));
    }
    Ok(())
}

/// Безопасно присоединить относительный путь к корню.
///
/// Отклоняет абсолютные пути, UNC, диски (`C:`), `..`, `.`, пустые компоненты,
/// управляющие символы, ADS (`:`), зарезервированные имена Windows и хвостовые
/// пробелы/точки. Сепараторы `/` и `\` нормализуются.
pub fn safe_join(root: &Path, relative: &str) -> Result<PathBuf, NetError> {
    if root.as_os_str().is_empty() {
        return Err(NetError::InvalidPath("пустой корень".to_string()));
    }
    if relative.is_empty() {
        return Err(NetError::InvalidPath(
            "пустой относительный путь".to_string(),
        ));
    }
    if relative.starts_with('/') || relative.starts_with('\\') {
        return Err(NetError::InvalidPath(relative.to_string()));
    }
    if relative.contains('\0') {
        return Err(NetError::InvalidPath(relative.to_string()));
    }
    let mut out = root.to_path_buf();
    let mut parts = 0usize;
    for component in relative.split(['/', '\\']) {
        // Одиночный хвостовой сепаратор недопустим (пустой компонент).
        validate_component(component, relative)?;
        out.push(component);
        parts += 1;
    }
    if parts == 0 {
        return Err(NetError::InvalidPath(relative.to_string()));
    }
    Ok(out)
}

fn validate_plain_file_name(name: &str, err: fn(String) -> NetError) -> Result<(), NetError> {
    if name.is_empty() || name == "." || name == ".." {
        return Err(err(name.to_string()));
    }
    if name.contains('/') || name.contains('\\') || name.contains(':') || name.contains('\0') {
        return Err(err(name.to_string()));
    }
    validate_component(name, name).map_err(|_| err(name.to_string()))
}

/// Путь конфликтной копии для итогового файла.
///
/// `attempt = 1` → `<stem>.conflict-copy[.ext]`,
/// `attempt = 2` → `<stem>.conflict-copy-2[.ext]` и т. д.
pub fn conflict_copy_path(final_path: &Path, attempt: u32) -> Result<PathBuf, NetError> {
    if attempt == 0 {
        return Err(NetError::InvalidConflictAttempt);
    }
    let parent = final_path.parent().ok_or_else(|| {
        NetError::InvalidPath("у итогового пути нет родительского каталога".to_string())
    })?;
    let file_name = final_path
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| NetError::InvalidPath("некорректное имя итогового файла".to_string()))?;
    let (stem, ext) = match file_name.rsplit_once('.') {
        Some((stem, ext)) if !stem.is_empty() && !ext.is_empty() => (stem, Some(ext)),
        _ => (file_name, None),
    };
    let suffix = if attempt == 1 {
        CONFLICT_MARKER.to_string()
    } else {
        format!("{CONFLICT_MARKER}-{attempt}")
    };
    let name = match ext {
        Some(ext) => format!("{stem}.{suffix}.{ext}"),
        None => format!("{stem}.{suffix}"),
    };
    Ok(parent.join(name))
}

/// Состояние целевого файла на приёмнике (результат пробного запроса ФС).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DestinationState {
    /// Файла ещё нет.
    Absent,
    /// Файл с тем же содержимым уже есть; флаг — изменились ли метаданные
    /// (mtime/права/атрибуты), что требует сохранения конфликтной копии.
    Identical { metadata_changed: bool },
    /// По целевому пути лежит файл с другим содержимым.
    Different,
}

/// Действие, которое нужно выполнить после проверки BLAKE3 временного файла.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum IngestOutcome {
    /// Атомарный rename временного файла в итоговый путь.
    Rename { from: PathBuf, to: PathBuf },
    /// Дубликат: временный файл можно удалить после проверки хеша.
    Deduplicate,
    /// Сохранить как `.conflict-copy` (перемещением временного файла).
    ConflictCopy { from: PathBuf, to: PathBuf },
}

/// План приёма одного файла (чистая функция, без обращения к ФС).
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct IngestPlan {
    /// Временный файл `.sync-tmp/<tmp_name>`, который нужно проверить.
    pub tmp_path: PathBuf,
    /// Канонический целевой путь `/YYYY/MM/DD/<hash>[.<ext>]`.
    pub final_path: PathBuf,
    /// Ожидаемый BLAKE3 (нижний hex).
    pub expected_hash: String,
    /// Итоговое действие.
    pub outcome: IngestOutcome,
}

/// Построить план приёма файла.
///
/// Шаги конвейера: записать во временный файл в `.sync-tmp`, вычислить BLAKE3
/// и сравнить с `hash_hex`, затем выполнить `outcome` (атомарный rename в
/// пределах одного корня). При коллизии или изменении метаданных — конфликтная
/// копия с номером `conflict_attempt` (1-based).
#[allow(clippy::too_many_arguments)]
pub fn plan_ingest(
    root: &Path,
    tmp_file_name: &str,
    hash_hex: &str,
    extension: &str,
    date: DateParts,
    destination: DestinationState,
    conflict_attempt: u32,
) -> Result<IngestPlan, NetError> {
    validate_plain_file_name(tmp_file_name, NetError::InvalidTmpName)?;
    let hash = validate_content_hash(hash_hex)?;
    let ext = normalize_extension(extension)?;
    // Повторная валидация даты (DateParts можно собрать только через new,
    // но поля публичные — защищаемся от некорректных значений).
    let date = DateParts::new(date.year, date.month, date.day)?;

    let tmp_rel = format!("{SYNC_TMP_DIR}/{tmp_file_name}");
    let tmp_path = safe_join(root, &tmp_rel)?;

    let file_name = if ext.is_empty() {
        hash.clone()
    } else {
        format!("{hash}.{ext}")
    };
    let rel = format!(
        "{:04}/{:02}/{:02}/{file_name}",
        date.year, date.month, date.day
    );
    let final_path = safe_join(root, &rel)?;

    let outcome = match destination {
        DestinationState::Absent => IngestOutcome::Rename {
            from: tmp_path.clone(),
            to: final_path.clone(),
        },
        DestinationState::Identical {
            metadata_changed: false,
        } => IngestOutcome::Deduplicate,
        DestinationState::Identical {
            metadata_changed: true,
        }
        | DestinationState::Different => {
            let to = conflict_copy_path(&final_path, conflict_attempt)?;
            IngestOutcome::ConflictCopy {
                from: tmp_path.clone(),
                to,
            }
        }
    };

    Ok(IngestPlan {
        tmp_path,
        final_path,
        expected_hash: hash,
        outcome,
    })
}

/// Проверить BLAKE3 буфера перед коммитом (constant-time сравнение).
pub fn verify_ingested_bytes(bytes: &[u8], expected_hash_hex: &str) -> Result<(), NetError> {
    let expected = validate_content_hash(expected_hash_hex)?;
    let actual = blake3::hash(bytes).to_hex().to_string();
    if crate::tls_pin::constant_time_eq(expected.as_bytes(), actual.as_bytes()) {
        Ok(())
    } else {
        Err(NetError::HashMismatch { expected, actual })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn day() -> DateParts {
        DateParts::new(2026, 12, 30).unwrap()
    }

    #[test]
    fn hash_validation() {
        let hash = "a".repeat(64);
        assert_eq!(validate_content_hash(&hash).unwrap(), hash);
        let upper = "A".repeat(64);
        assert_eq!(validate_content_hash(&upper).unwrap(), "a".repeat(64));
        assert!(validate_content_hash(&"a".repeat(63)).is_err());
        assert!(validate_content_hash(&"a".repeat(65)).is_err());
        assert!(validate_content_hash(&"г".repeat(64)).is_err());
        assert!(validate_content_hash(
            "../aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        )
        .is_err());
    }

    #[test]
    fn extension_validation() {
        assert_eq!(validate_extension("JPG").unwrap(), "jpg");
        assert_eq!(validate_extension(".PNG").unwrap(), "png");
        assert_eq!(normalize_extension("").unwrap(), "");
        assert_eq!(normalize_extension(".").unwrap(), "");
        assert!(validate_extension("").is_err());
        assert!(validate_extension(".").is_err());
        assert!(validate_extension("tar.gz").is_err());
        assert!(validate_extension("jpg ").is_ok()); // trim разрешён
        assert!(validate_extension("jpg/../exe").is_err());
        assert!(validate_extension("exe\0").is_err());
        assert!(validate_extension("жпг").is_err());
        assert!(validate_extension(&"a".repeat(17)).is_err());
        assert!(validate_extension(&"a".repeat(16)).is_ok());
    }

    #[test]
    fn date_validation_and_leap_years() {
        assert!(DateParts::new(2024, 2, 29).is_ok());
        assert!(DateParts::new(2023, 2, 29).is_err());
        assert!(DateParts::new(2000, 2, 29).is_ok());
        assert!(DateParts::new(1900, 2, 29).is_err());
        assert!(DateParts::new(2026, 4, 31).is_err());
        assert!(DateParts::new(2026, 13, 1).is_err());
        assert!(DateParts::new(2026, 0, 1).is_err());
        assert!(DateParts::new(2026, 1, 0).is_err());
        assert!(DateParts::new(1969, 12, 31).is_err());
        assert!(DateParts::new(10000, 1, 1).is_err());
    }

    #[test]
    fn safe_join_rejects_traversal_and_windows_quirks() {
        let root = Path::new("D:\\sync");
        assert_eq!(
            safe_join(root, "2026/12/30/abc.jpg").unwrap(),
            root.join("2026").join("12").join("30").join("abc.jpg")
        );
        assert_eq!(
            safe_join(root, "a\\b/c.txt").unwrap(),
            root.join("a").join("b").join("c.txt")
        );
        let bad = [
            "",
            "/etc/passwd",
            "\\windows\\system32",
            "..",
            "../x",
            "a/../../b",
            "a/./b",
            "a//b",
            "C:/Windows/win.ini",
            "C:relative",
            "a\\..\\..\\b",
            "file.txt:stream",
            "con",
            "CON.txt",
            "nul",
            "COM1",
            "LPT9.log",
            "trailing.",
            "trailing ",
            "bad<name",
            "bad|name",
            "bad*name",
            "bad?name",
            "bad\"name",
            "bad\0name",
            "bad\nname",
            "a/",
        ];
        for rel in bad {
            assert!(
                matches!(safe_join(root, rel), Err(NetError::InvalidPath(_))),
                "должен быть отклонён: {rel:?}"
            );
        }
        assert!(safe_join(Path::new(""), "a").is_err());
    }

    #[test]
    fn conflict_copy_names() {
        let final_path = Path::new("/root/2026/12/30/abcd.jpg");
        assert_eq!(
            conflict_copy_path(final_path, 1).unwrap(),
            PathBuf::from("/root/2026/12/30/abcd.conflict-copy.jpg")
        );
        assert_eq!(
            conflict_copy_path(final_path, 2).unwrap(),
            PathBuf::from("/root/2026/12/30/abcd.conflict-copy-2.jpg")
        );
        assert_eq!(
            conflict_copy_path(Path::new("/root/noext"), 1).unwrap(),
            PathBuf::from("/root/noext.conflict-copy")
        );
        assert!(matches!(
            conflict_copy_path(final_path, 0),
            Err(NetError::InvalidConflictAttempt)
        ));
    }

    #[test]
    fn plan_absent_renames_atomically_into_dated_path() {
        let root = Path::new("D:\\sync");
        let hash = "AB".repeat(32);
        let plan = plan_ingest(
            root,
            "upload-1.part",
            &hash,
            ".JPG",
            day(),
            DestinationState::Absent,
            1,
        )
        .expect("plan");
        assert_eq!(plan.expected_hash, "ab".repeat(32));
        assert_eq!(plan.tmp_path, root.join(".sync-tmp").join("upload-1.part"));
        assert_eq!(
            plan.final_path,
            root.join("2026")
                .join("12")
                .join("30")
                .join(format!("{}.jpg", "ab".repeat(32)))
        );
        assert_eq!(
            plan.outcome,
            IngestOutcome::Rename {
                from: plan.tmp_path.clone(),
                to: plan.final_path.clone()
            }
        );
    }

    #[test]
    fn plan_identical_dedupes_or_conflicts_on_metadata_change() {
        let root = Path::new("/data");
        let hash = "0f".repeat(32);
        let dedupe = plan_ingest(
            root,
            "tmp.part",
            &hash,
            "png",
            day(),
            DestinationState::Identical {
                metadata_changed: false,
            },
            1,
        )
        .unwrap();
        assert_eq!(dedupe.outcome, IngestOutcome::Deduplicate);

        let conflict = plan_ingest(
            root,
            "tmp.part",
            &hash,
            "png",
            day(),
            DestinationState::Identical {
                metadata_changed: true,
            },
            3,
        )
        .unwrap();
        let expected_to = PathBuf::from(format!(
            "/data/2026/12/30/{}.conflict-copy-3.png",
            "0f".repeat(32)
        ));
        assert_eq!(
            conflict.outcome,
            IngestOutcome::ConflictCopy {
                from: conflict.tmp_path.clone(),
                to: expected_to,
            }
        );
        assert_eq!(
            conflict.final_path.file_name().unwrap().to_str().unwrap(),
            format!("{}.png", "0f".repeat(32))
        );
    }

    #[test]
    fn plan_different_content_creates_conflict_copy() {
        let root = Path::new("/data");
        let hash = "11".repeat(32);
        let plan = plan_ingest(
            root,
            "x.part",
            &hash,
            "",
            day(),
            DestinationState::Different,
            1,
        )
        .unwrap();
        assert_eq!(
            plan.outcome,
            IngestOutcome::ConflictCopy {
                from: root.join(".sync-tmp").join("x.part"),
                to: root
                    .join("2026")
                    .join("12")
                    .join("30")
                    .join(format!("{}.conflict-copy", hash)),
            }
        );
    }

    #[test]
    fn plan_rejects_unsafe_tmp_and_inputs() {
        let root = Path::new("/data");
        let hash = "22".repeat(32);
        for bad_tmp in [
            "../escape.part",
            "a/b.part",
            "a\\b.part",
            "",
            "..",
            "C:x",
            "nul.part",
        ] {
            assert!(
                plan_ingest(
                    root,
                    bad_tmp,
                    &hash,
                    "jpg",
                    day(),
                    DestinationState::Absent,
                    1
                )
                .is_err(),
                "tmp={bad_tmp:?}"
            );
        }
        assert!(plan_ingest(
            root,
            "ok.part",
            &"z".repeat(64),
            "jpg",
            day(),
            DestinationState::Absent,
            1
        )
        .is_err());
        assert!(plan_ingest(
            root,
            "ok.part",
            &hash,
            "../jpg",
            day(),
            DestinationState::Absent,
            1
        )
        .is_err());
        assert!(plan_ingest(
            root,
            "ok.part",
            &hash,
            "jpg",
            DateParts {
                year: 2026,
                month: 2,
                day: 31
            },
            DestinationState::Absent,
            1
        )
        .is_err());
        assert!(plan_ingest(
            root,
            "ok.part",
            &hash,
            "jpg",
            day(),
            DestinationState::Different,
            0
        )
        .is_err());
        assert!(plan_ingest(
            Path::new(""),
            "ok.part",
            &hash,
            "jpg",
            day(),
            DestinationState::Absent,
            1
        )
        .is_err());
    }

    #[test]
    fn verify_ingested_bytes_detects_mismatch() {
        let data = b"hello ingest";
        let expected = blake3::hash(data).to_hex().to_string();
        assert!(verify_ingested_bytes(data, &expected).is_ok());
        assert!(verify_ingested_bytes(data, &expected.to_uppercase()).is_ok());
        let mut tampered = data.to_vec();
        tampered[0] ^= 1;
        match verify_ingested_bytes(&tampered, &expected) {
            Err(NetError::HashMismatch {
                expected: e,
                actual: a,
            }) => {
                assert_eq!(e, expected);
                assert_ne!(a, expected);
            }
            other => panic!("ожидалась ошибка хеша, получено {other:?}"),
        }
        assert!(verify_ingested_bytes(data, "not-a-hash").is_err());
    }
}
