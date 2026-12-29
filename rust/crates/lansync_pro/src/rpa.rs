//! Visual RPA: JSON-шаги с ID элементов, валидация, воспроизведение за 2 с,
//! 0 токенов LLM.

use std::collections::HashMap;

use serde::{Deserialize, Serialize};

use crate::ProError;

/// Псевдоним ошибки RPA.
pub type RpaError = ProError;

/// Максимум шагов в скрипте.
pub const MAX_RPA_STEPS: usize = 128;
/// Максимальная длина вводимого текста.
pub const MAX_TYPE_LEN: usize = 2_000;
/// Максимальный один Wait-шаг (мс).
pub const MAX_WAIT_MS: u64 = REPLAY_BUDGET_MS;
/// Бюджет воспроизведения: 2 секунды.
pub const REPLAY_BUDGET_MS: u64 = 2_000;
/// Максимум клавиш в одном Hotkey.
pub const MAX_HOTKEY_KEYS: usize = 4;

/// Элемент интерфейса, полученный из UIA-дерева.
#[derive(Debug, Clone, PartialEq)]
pub struct ElementTarget {
    pub id: String,
    pub x: f32,
    pub y: f32,
    pub label: Option<String>,
}

/// Карта элементов по ID.
pub type RpaElementMap = HashMap<String, ElementTarget>;

/// Шаг скрипта (JSON: `{"action": "...", ...}`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "action", rename_all = "snake_case")]
pub enum RpaStep {
    Wait {
        ms: u64,
    },
    Click {
        element_id: String,
    },
    Type {
        element_id: String,
        text: String,
    },
    Hotkey {
        keys: Vec<String>,
    },
    AssertText {
        element_id: String,
        expected: String,
    },
}

/// Скрипт Visual RPA.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct RpaScript {
    pub name: String,
    pub version: u32,
    pub steps: Vec<RpaStep>,
}

/// Разобранное действие с координатами элемента.
#[derive(Debug, Clone, PartialEq)]
pub enum ExecutableAction {
    Wait {
        ms: u64,
    },
    Click {
        element_id: String,
        x: f32,
        y: f32,
    },
    Type {
        element_id: String,
        x: f32,
        y: f32,
        text: String,
    },
    Hotkey {
        keys: Vec<String>,
    },
    AssertText {
        element_id: String,
        expected: String,
    },
}

/// Отчёт о воспроизведении.
#[derive(Debug, Clone, PartialEq)]
pub struct RunReport {
    pub script_name: String,
    pub actions: Vec<ExecutableAction>,
    pub simulated_duration_ms: u64,
    /// Всегда 0: воспроизведение не использует LLM.
    pub tokens_used: u32,
    /// Всегда 0: обращений к LLM нет.
    pub llm_calls: u32,
}

/// Разобрать JSON-скрипт (структурная валидация частично выполняется позже,
/// при `validate_script`/`run_script`).
pub fn parse_script(json: &str) -> Result<RpaScript, ProError> {
    let script: RpaScript =
        serde_json::from_str(json).map_err(|e| ProError::Serialization(e.to_string()))?;
    validate_structure(&script)?;
    Ok(script)
}

fn validate_element_id(id: &str) -> Result<(), ProError> {
    if id.is_empty() || id.chars().count() > 128 {
        return Err(ProError::InvalidParam("element_id: длина 1..=128".into()));
    }
    if !id
        .chars()
        .all(|c| c.is_alphanumeric() || matches!(c, '_' | '-' | '.' | ':'))
    {
        return Err(ProError::InvalidParam(format!(
            "element_id содержит недопустимые символы: {id}"
        )));
    }
    Ok(())
}

fn validate_structure(script: &RpaScript) -> Result<(), ProError> {
    if script.name.trim().is_empty() {
        return Err(ProError::InvalidParam(
            "имя скрипта не может быть пустым".into(),
        ));
    }
    if script.name.chars().count() > 128 {
        return Err(ProError::InvalidParam(
            "имя скрипта длиннее 128 символов".into(),
        ));
    }
    if script.version != 1 {
        return Err(ProError::InvalidParam(format!(
            "неподдерживаемая версия скрипта: {}",
            script.version
        )));
    }
    if script.steps.is_empty() {
        return Err(ProError::InvalidParam("скрипт не содержит шагов".into()));
    }
    if script.steps.len() > MAX_RPA_STEPS {
        return Err(ProError::InvalidParam(format!(
            "шагов {} больше максимума {MAX_RPA_STEPS}",
            script.steps.len()
        )));
    }
    for (idx, step) in script.steps.iter().enumerate() {
        match step {
            RpaStep::Wait { ms } => {
                if *ms == 0 || *ms > MAX_WAIT_MS {
                    return Err(ProError::InvalidParam(format!(
                        "шаг {idx}: Wait {ms} мс вне 1..={MAX_WAIT_MS}"
                    )));
                }
            }
            RpaStep::Click { element_id } => validate_element_id(element_id)?,
            RpaStep::Type { element_id, text } => {
                validate_element_id(element_id)?;
                if text.is_empty() || text.chars().count() > MAX_TYPE_LEN {
                    return Err(ProError::InvalidParam(format!(
                        "шаг {idx}: текст 1..={MAX_TYPE_LEN} символов"
                    )));
                }
                if text.contains('\0') {
                    return Err(ProError::InvalidParam(format!("шаг {idx}: NUL в тексте")));
                }
            }
            RpaStep::Hotkey { keys } => {
                if keys.is_empty() || keys.len() > MAX_HOTKEY_KEYS {
                    return Err(ProError::InvalidParam(format!(
                        "шаг {idx}: клавиш 1..={MAX_HOTKEY_KEYS}"
                    )));
                }
                for key in keys {
                    if key.is_empty()
                        || key.chars().count() > 32
                        || key.chars().any(|c| c.is_control())
                    {
                        return Err(ProError::InvalidParam(format!(
                            "шаг {idx}: некорректная клавиша {key:?}"
                        )));
                    }
                }
            }
            RpaStep::AssertText {
                element_id,
                expected,
            } => {
                validate_element_id(element_id)?;
                if expected.is_empty() || expected.chars().count() > 500 {
                    return Err(ProError::InvalidParam(format!(
                        "шаг {idx}: expected 1..=500 символов"
                    )));
                }
            }
        }
    }
    Ok(())
}

fn validate_elements(elements: &RpaElementMap) -> Result<(), ProError> {
    for (key, target) in elements {
        validate_element_id(key)?;
        if target.id != *key {
            return Err(ProError::InvalidParam(format!(
                "ключ карты {key} не совпадает с id элемента {}",
                target.id
            )));
        }
        if !target.x.is_finite() || !target.y.is_finite() {
            return Err(ProError::InvalidParam(format!(
                "элемент {key}: нечисловые координаты"
            )));
        }
        if let Some(label) = &target.label {
            if label.chars().count() > 256 {
                return Err(ProError::InvalidParam(format!(
                    "элемент {key}: label длиннее 256 символов"
                )));
            }
        }
    }
    Ok(())
}

fn referenced_element(step: &RpaStep) -> Option<&str> {
    match step {
        RpaStep::Click { element_id }
        | RpaStep::Type { element_id, .. }
        | RpaStep::AssertText { element_id, .. } => Some(element_id),
        RpaStep::Wait { .. } | RpaStep::Hotkey { .. } => None,
    }
}

/// Полная валидация скрипта против карты элементов UIA.
pub fn validate_script(script: &RpaScript, elements: &RpaElementMap) -> Result<(), ProError> {
    validate_structure(script)?;
    validate_elements(elements)?;
    for (idx, step) in script.steps.iter().enumerate() {
        if let Some(id) = referenced_element(step) {
            if !elements.contains_key(id) {
                return Err(ProError::InvalidParam(format!(
                    "шаг {idx}: элемент {id:?} отсутствует в карте UIA"
                )));
            }
        }
    }
    Ok(())
}

/// Воспроизвести скрипт: валидация + план действий без участия LLM.
///
/// `budget_ms` — лимит длительности (Wait-шаги); при превышении возвращается
/// `ProError::BudgetExceeded`. Для стандартного лимита 2 с используйте
/// `REPLAY_BUDGET_MS`.
pub fn run_script(
    script: &RpaScript,
    elements: &RpaElementMap,
    budget_ms: u64,
) -> Result<RunReport, ProError> {
    validate_script(script, elements)?;
    let mut actions = Vec::with_capacity(script.steps.len());
    let mut elapsed = 0u64;
    for step in &script.steps {
        match step {
            RpaStep::Wait { ms } => {
                elapsed = elapsed.saturating_add(*ms);
                if elapsed > budget_ms {
                    return Err(ProError::BudgetExceeded {
                        needed_ms: elapsed,
                        budget_ms,
                    });
                }
                actions.push(ExecutableAction::Wait { ms: *ms });
            }
            RpaStep::Click { element_id } => {
                let target = &elements[element_id];
                actions.push(ExecutableAction::Click {
                    element_id: element_id.clone(),
                    x: target.x,
                    y: target.y,
                });
            }
            RpaStep::Type { element_id, text } => {
                let target = &elements[element_id];
                actions.push(ExecutableAction::Type {
                    element_id: element_id.clone(),
                    x: target.x,
                    y: target.y,
                    text: text.clone(),
                });
            }
            RpaStep::Hotkey { keys } => {
                actions.push(ExecutableAction::Hotkey { keys: keys.clone() })
            }
            RpaStep::AssertText {
                element_id,
                expected,
            } => actions.push(ExecutableAction::AssertText {
                element_id: element_id.clone(),
                expected: expected.clone(),
            }),
        }
    }
    Ok(RunReport {
        script_name: script.name.clone(),
        actions,
        simulated_duration_ms: elapsed,
        tokens_used: 0,
        llm_calls: 0,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn elements() -> RpaElementMap {
        let mut map = HashMap::new();
        map.insert(
            "btn_save".to_string(),
            ElementTarget {
                id: "btn_save".into(),
                x: 120.0,
                y: 48.0,
                label: Some("Сохранить".into()),
            },
        );
        map.insert(
            "input_name".to_string(),
            ElementTarget {
                id: "input_name".into(),
                x: 300.5,
                y: 210.25,
                label: Some("Имя".into()),
            },
        );
        map.insert(
            "label_status".to_string(),
            ElementTarget {
                id: "label_status".into(),
                x: 10.0,
                y: 10.0,
                label: None,
            },
        );
        map
    }

    const VALID_JSON: &str = r#"{
        "name": "Сохранить отчёт",
        "version": 1,
        "steps": [
            {"action": "wait", "ms": 300},
            {"action": "click", "element_id": "btn_save"},
            {"action": "type", "element_id": "input_name", "text": "Отчёт 2026"},
            {"action": "hotkey", "keys": ["ctrl", "s"]},
            {"action": "assert_text", "element_id": "label_status", "expected": "Сохранено"}
        ]
    }"#;

    #[test]
    fn parse_validate_and_run_within_2s_with_zero_tokens() {
        let script = parse_script(VALID_JSON).unwrap();
        assert_eq!(script.name, "Сохранить отчёт");
        assert_eq!(script.version, 1);
        assert_eq!(script.steps.len(), 5);
        let map = elements();
        validate_script(&script, &map).unwrap();

        let report = run_script(&script, &map, REPLAY_BUDGET_MS).unwrap();
        assert_eq!(REPLAY_BUDGET_MS, 2_000);
        assert_eq!(report.script_name, "Сохранить отчёт");
        assert_eq!(report.simulated_duration_ms, 300);
        assert_eq!(report.tokens_used, 0);
        assert_eq!(report.llm_calls, 0);
        assert_eq!(report.actions.len(), 5);
        assert_eq!(report.actions[0], ExecutableAction::Wait { ms: 300 });
        assert_eq!(
            report.actions[1],
            ExecutableAction::Click {
                element_id: "btn_save".into(),
                x: 120.0,
                y: 48.0
            }
        );
        assert_eq!(
            report.actions[2],
            ExecutableAction::Type {
                element_id: "input_name".into(),
                x: 300.5,
                y: 210.25,
                text: "Отчёт 2026".into()
            }
        );
        assert_eq!(
            report.actions[3],
            ExecutableAction::Hotkey {
                keys: vec!["ctrl".into(), "s".into()]
            }
        );
        assert_eq!(
            report.actions[4],
            ExecutableAction::AssertText {
                element_id: "label_status".into(),
                expected: "Сохранено".into()
            }
        );
    }

    #[test]
    fn total_wait_over_budget_is_rejected() {
        let script = RpaScript {
            name: "долгий".into(),
            version: 1,
            steps: vec![
                RpaStep::Wait { ms: 1_200 },
                RpaStep::Click {
                    element_id: "btn_save".into(),
                },
                RpaStep::Wait { ms: 1_200 },
            ],
        };
        let map = elements();
        validate_script(&script, &map).unwrap();
        let err = run_script(&script, &map, REPLAY_BUDGET_MS).unwrap_err();
        assert_eq!(
            err,
            ProError::BudgetExceeded {
                needed_ms: 2_400,
                budget_ms: 2_000
            }
        );
        // Ровно 2000 мс — допустимо.
        let exact = RpaScript {
            name: "ровно".into(),
            version: 1,
            steps: vec![
                RpaStep::Wait { ms: 1_000 },
                RpaStep::Click {
                    element_id: "btn_save".into(),
                },
                RpaStep::Wait { ms: 1_000 },
            ],
        };
        let report = run_script(&exact, &map, REPLAY_BUDGET_MS).unwrap();
        assert_eq!(report.simulated_duration_ms, 2_000);
        // Один Wait больше 2000 мс отклоняется уже валидацией структуры.
        let too_long = RpaScript {
            name: "x".into(),
            version: 1,
            steps: vec![RpaStep::Wait { ms: 2_001 }],
        };
        assert!(validate_script(&too_long, &map).is_err());
    }

    #[test]
    fn unknown_elements_and_invalid_maps_rejected() {
        let map = elements();
        let script = RpaScript {
            name: "x".into(),
            version: 1,
            steps: vec![RpaStep::Click {
                element_id: "missing".into(),
            }],
        };
        let err = validate_script(&script, &map).unwrap_err();
        assert!(matches!(err, ProError::InvalidParam(_)));
        assert!(run_script(&script, &map, REPLAY_BUDGET_MS).is_err());

        // Несоответствие ключа и id / нечисловые координаты.
        let mut bad_map = map.clone();
        bad_map.insert(
            "other".into(),
            ElementTarget {
                id: "different".into(),
                x: 1.0,
                y: 1.0,
                label: None,
            },
        );
        let ok_script = RpaScript {
            name: "x".into(),
            version: 1,
            steps: vec![RpaStep::Click {
                element_id: "btn_save".into(),
            }],
        };
        assert!(validate_script(&ok_script, &bad_map).is_err());
        let mut nan_map = HashMap::new();
        nan_map.insert(
            "btn_save".into(),
            ElementTarget {
                id: "btn_save".into(),
                x: f32::NAN,
                y: 0.0,
                label: None,
            },
        );
        assert!(validate_script(&ok_script, &nan_map).is_err());
    }

    #[test]
    fn invalid_scripts_and_json_are_rejected() {
        // Битый JSON.
        assert!(parse_script("{not json").is_err());
        // Неизвестное поле (deny_unknown_fields).
        let unknown_field =
            r#"{"name":"x","version":1,"steps":[{"action":"click","element_id":"a"}],"extra":1}"#;
        assert!(parse_script(unknown_field).is_err());
        // Неизвестное действие.
        let unknown_action =
            r#"{"name":"x","version":1,"steps":[{"action":"eval_js","code":"1"}]}"#;
        assert!(parse_script(unknown_action).is_err());
        // Пустые шаги / неверная версия / пустое имя.
        for bad in [
            r#"{"name":"x","version":1,"steps":[]}"#,
            r#"{"name":"x","version":2,"steps":[{"action":"click","element_id":"a"}]}"#,
            r#"{"name":" ","version":1,"steps":[{"action":"click","element_id":"a"}]}"#,
            r#"{"name":"x","version":1,"steps":[{"action":"wait","ms":0}]}"#,
            r#"{"name":"x","version":1,"steps":[{"action":"click","element_id":"bad id"}]}"#,
            r#"{"name":"x","version":1,"steps":[{"action":"hotkey","keys":[]}]}"#,
            r#"{"name":"x","version":1,"steps":[{"action":"type","element_id":"a","text":""}]}"#,
        ] {
            assert!(parse_script(bad).is_err(), "должно отклоняться: {bad}");
        }
        // Слишком много шагов.
        let steps = vec![
            RpaStep::Click {
                element_id: "btn_save".into()
            };
            MAX_RPA_STEPS + 1
        ];
        let big = RpaScript {
            name: "big".into(),
            version: 1,
            steps,
        };
        let map = elements();
        assert!(validate_script(&big, &map).is_err());
        // Слишком длинный текст.
        let long_text = "a".repeat(MAX_TYPE_LEN + 1);
        let script = RpaScript {
            name: "x".into(),
            version: 1,
            steps: vec![RpaStep::Type {
                element_id: "input_name".into(),
                text: long_text,
            }],
        };
        assert!(validate_script(&script, &map).is_err());
        // Слишком много клавиш в Hotkey.
        let script = RpaScript {
            name: "x".into(),
            version: 1,
            steps: vec![RpaStep::Hotkey {
                keys: vec!["a".into(), "b".into(), "c".into(), "d".into(), "e".into()],
            }],
        };
        assert!(validate_script(&script, &map).is_err());
    }

    #[test]
    fn click_only_script_runs_instantly() {
        let script = parse_script(
            r#"{"name":"Клик","version":1,"steps":[{"action":"click","element_id":"btn_save"}]}"#,
        )
        .unwrap();
        let report = run_script(&script, &elements(), REPLAY_BUDGET_MS).unwrap();
        assert_eq!(report.simulated_duration_ms, 0);
        assert_eq!(report.tokens_used, 0);
        assert_eq!(report.actions.len(), 1);
    }
}
