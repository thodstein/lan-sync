//! Потоковый SSE-парсер: `data:` строки, `[DONE]`, частичные и многобайтовые
//! (UTF-8) чанки, комментарии, `event:`/`id:`.

/// Событие Server-Sent Events.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SseEvent {
    /// Сообщение с данными (`data:` строки, склеенные через `\n`).
    Message {
        event: Option<String>,
        data: String,
        id: Option<String>,
    },
    /// Терминальный маркер `data: [DONE]`.
    Done,
}

/// Инкрементальный SSE-парсер, устойчивый к произвольному разбиению потока
/// на чанки (включая разрыв многобайтового UTF-8 символа).
#[derive(Debug, Default, Clone)]
pub struct SseParser {
    buffer: Vec<u8>,
    data_lines: Vec<String>,
    event: Option<String>,
    id: Option<String>,
}

impl SseParser {
    pub fn new() -> Self {
        Self::default()
    }

    /// Добавить очередной чанк байтов и получить готовые события.
    pub fn push(&mut self, chunk: &[u8]) -> Vec<SseEvent> {
        self.buffer.extend_from_slice(chunk);
        let mut events = Vec::new();
        while let Some(pos) = self.buffer.iter().position(|b| *b == b'\n') {
            let mut line: Vec<u8> = self.buffer.drain(..=pos).collect();
            // Убираем \n и опциональный \r.
            line.pop();
            if line.last() == Some(&b'\r') {
                line.pop();
            }
            let line = String::from_utf8_lossy(&line).into_owned();
            self.process_line(&line, &mut events);
        }
        events
    }

    /// Завершить поток: обработать незавершённую строку/событие без пустой
    /// строки в конце. Возвращает оставшиеся события.
    pub fn finish(&mut self) -> Vec<SseEvent> {
        let mut events = Vec::new();
        if !self.buffer.is_empty() {
            let mut line = std::mem::take(&mut self.buffer);
            if line.last() == Some(&b'\r') {
                line.pop();
            }
            let line = String::from_utf8_lossy(&line).into_owned();
            self.process_line(&line, &mut events);
        }
        self.dispatch(&mut events);
        events
    }

    fn process_line(&mut self, line: &str, events: &mut Vec<SseEvent>) {
        if line.is_empty() {
            self.dispatch(events);
            return;
        }
        if line.starts_with(':') {
            // Комментарий/keep-alive.
            return;
        }
        let (field, value) = match line.split_once(':') {
            Some((field, rest)) => (field, rest.strip_prefix(' ').unwrap_or(rest)),
            None => (line, ""),
        };
        match field {
            "data" => self.data_lines.push(value.to_string()),
            "event" => self.event = Some(value.to_string()),
            "id" if !value.contains('\0') => self.id = Some(value.to_string()),
            // retry и неизвестные поля игнорируются.
            _ => {}
        }
    }

    fn dispatch(&mut self, events: &mut Vec<SseEvent>) {
        let event_name = self.event.take();
        let event_id = self.id.take();
        if self.data_lines.is_empty() {
            return;
        }
        let data = std::mem::take(&mut self.data_lines).join("\n");
        if data == "[DONE]" {
            events.push(SseEvent::Done);
        } else {
            events.push(SseEvent::Message {
                event: event_name,
                data,
                id: event_id,
            });
        }
    }
}

/// Извлечь текстовую дельту из JSON-данных SSE.
///
/// Поддерживаются форматы:
/// * OpenAI-совместимый: `choices[0].delta.content` (строка);
/// * Gemini: `candidates[0].content.parts[*].text`;
/// * простой `{"text":"..."}` / `{"delta":"..."}`.
///
/// Возвращает `Ok(None)`, если в событии нет текста (например, служебный
/// чанк с ролью/usage), и ошибку при некорректном JSON.
pub fn extract_text_delta(data: &str) -> Result<Option<String>, crate::AiError> {
    let value: serde_json::Value = serde_json::from_str(data)
        .map_err(|e| crate::AiError::Sse(format!("некорректный JSON SSE: {e}")))?;
    if let Some(content) = value
        .get("choices")
        .and_then(|c| c.get(0))
        .and_then(|c| c.get("delta"))
        .and_then(|d| d.get("content"))
        .and_then(|t| t.as_str())
    {
        return Ok(Some(content.to_string()));
    }
    if let Some(parts) = value
        .get("candidates")
        .and_then(|c| c.get(0))
        .and_then(|c| c.get("content"))
        .and_then(|c| c.get("parts"))
        .and_then(|p| p.as_array())
    {
        let mut text = String::new();
        for part in parts {
            if let Some(t) = part.get("text").and_then(|t| t.as_str()) {
                text.push_str(t);
            }
        }
        if !text.is_empty() {
            return Ok(Some(text));
        }
        return Ok(None);
    }
    for key in ["text", "delta"] {
        if let Some(t) = value.get(key).and_then(|t| t.as_str()) {
            return Ok(Some(t.to_string()));
        }
    }
    Ok(None)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn msg(data: &str) -> SseEvent {
        SseEvent::Message {
            event: None,
            data: data.to_string(),
            id: None,
        }
    }

    #[test]
    fn single_and_multiple_events_in_one_chunk() {
        let mut p = SseParser::new();
        let events = p.push(b"data: {\"a\":1}\n\ndata: {\"a\":2}\n\n");
        assert_eq!(events, vec![msg("{\"a\":1}"), msg("{\"a\":2}")]);
        assert!(p.push(b"").is_empty());
    }

    #[test]
    fn partial_chunks_line_and_event_boundaries() {
        let mut p = SseParser::new();
        assert!(p.push(b"da").is_empty());
        assert!(p.push(b"ta: hel").is_empty());
        assert!(p.push(b"lo\n").is_empty());
        // Пустая строка приходит следующим чанком.
        let events = p.push(b"\ndata: world\n\n");
        assert_eq!(events, vec![msg("hello"), msg("world")]);
    }

    #[test]
    fn multi_line_data_is_joined_with_newline() {
        let mut p = SseParser::new();
        let events = p.push(b"data: line1\ndata: line2\ndata:line3\n\n");
        assert_eq!(events, vec![msg("line1\nline2\nline3")]);
    }

    #[test]
    fn done_sentinel_and_finish_flush() {
        let mut p = SseParser::new();
        let events = p.push(b"data: [DONE]\n\n");
        assert_eq!(events, vec![SseEvent::Done]);
        // Без завершающей пустой строки событие выдаётся в finish().
        assert!(p.push(b"data: tail").is_empty());
        assert_eq!(p.finish(), vec![msg("tail")]);
        assert!(p.finish().is_empty());
    }

    #[test]
    fn comments_event_id_and_crlf() {
        let mut p = SseParser::new();
        let events = p.push(
            b": keep-alive\r\nevent: delta\r\nid: 42\r\ndata: payload\r\n\r\ndata: next\r\n\r\n",
        );
        assert_eq!(
            events,
            vec![
                SseEvent::Message {
                    event: Some("delta".into()),
                    data: "payload".into(),
                    id: Some("42".into()),
                },
                msg("next"),
            ]
        );
        // Строка без двоеточия — поле с пустым значением (игнорируется).
        let events = p.push(b"junk\ndata: x\n\n");
        assert_eq!(events, vec![msg("x")]);
    }

    #[test]
    fn multibyte_utf8_split_across_chunks() {
        let mut p = SseParser::new();
        let payload = "data: Привет, мир! 🌍\n\n";
        let bytes = payload.as_bytes();
        let mut all = Vec::new();
        // Подаём по одному байту — многобайтовые символы рвутся между чанками.
        for b in bytes {
            all.extend(p.push(&[*b]));
        }
        assert_eq!(all, vec![msg("Привет, мир! 🌍")]);
    }

    #[test]
    fn extract_openai_gemini_and_misc_deltas() {
        assert_eq!(
            extract_text_delta("{\"choices\":[{\"delta\":{\"content\":\"Привет\"}}]}").unwrap(),
            Some("Привет".to_string())
        );
        // Служебный чанк без content.
        assert_eq!(
            extract_text_delta("{\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}").unwrap(),
            None
        );
        assert_eq!(
            extract_text_delta(
                "{\"candidates\":[{\"content\":{\"parts\":[{\"text\":\"При\"},{\"text\":\"вет\"}]}}]}"
            )
            .unwrap(),
            Some("Привет".to_string())
        );
        assert_eq!(
            extract_text_delta("{\"candidates\":[{\"finishReason\":\"STOP\"}]}").unwrap(),
            None
        );
        assert_eq!(
            extract_text_delta("{\"text\":\"hi\"}").unwrap(),
            Some("hi".into())
        );
        assert_eq!(
            extract_text_delta("{\"delta\":\"d\"}").unwrap(),
            Some("d".into())
        );
        assert_eq!(extract_text_delta("{}").unwrap(), None);
        assert!(extract_text_delta("not json").is_err());
    }

    #[test]
    fn streaming_pipeline_with_json_and_done() {
        let mut p = SseParser::new();
        let mut text = String::new();
        let chunks: [&[u8]; 4] = [
            b"data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n",
            b"data: {\"choices\":[{\"delta\":{\"content\":\"lo \"}}]}\n\ndata: {\"choices\":[{\"delta\":{\"content\":\"",
            "мир".as_bytes(),
            b"\"}}]}\n\ndata: [DONE]\n\n",
        ];
        for chunk in chunks {
            for event in p.push(chunk) {
                match event {
                    SseEvent::Message { data, .. } => {
                        if let Some(delta) = extract_text_delta(&data).unwrap() {
                            text.push_str(&delta);
                        }
                    }
                    SseEvent::Done => {}
                }
            }
        }
        assert_eq!(text, "Hello мир");
        assert!(p.finish().is_empty());
    }
}
