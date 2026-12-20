// Load-time file facts belong to the base handle. Editable R metadata must
// never authorize an unrelated model, a projector or a derived intervention.
#[derive(PartialEq, Eq)]
struct ChatSource {
    path: String,
    len: u64,
    modified: std::time::SystemTime,
    threads: i32,
    #[cfg(unix)]
    file_id: (u64, u64),
}

impl ChatSource {
    fn capture(path: &str, threads: i32) -> Option<Self> {
        #[cfg(unix)]
        use std::os::unix::fs::MetadataExt;
        let path = std::path::absolute(path).ok()?;
        let file = std::fs::metadata(&path).ok()?;
        if !file.is_file() {
            return None;
        }
        Some(Self {
            path: path.into_os_string().into_string().ok()?,
            len: file.len(),
            modified: file.modified().ok()?,
            threads,
            #[cfg(unix)]
            file_id: (file.dev(), file.ino()),
        })
    }

    fn unchanged(&self) -> bool {
        Self::capture(&self.path, self.threads).as_ref() == Some(self)
    }

    fn verify(handle: &LlmHandle) -> Result<&Self, RebirthError> {
        let source = handle.chat_source.as_deref().ok_or_else(|| {
            async_argument(
                "m",
                "expected an unmodified Qwen2.5 Instruct CPU text handle",
            )
        })?;
        if !source.unchanged() {
            return Err(async_argument(
                "m",
                "model file changed or unavailable, reload the model",
            ));
        }
        Ok(source)
    }
}

// R checks the GGUF against the installed registry before submitting text.
#[extendr]
fn rebirth_chat_source(ptr: Robj) -> Robj {
    resolve(catch_unwind(AssertUnwindSafe(|| {
        let handle = checked_handle(&ptr)?;
        handle.run(|model| {
            let source = ChatSource::verify(handle)?;
            let meta = model.metadata();
            Ok(list!(
                ok = true,
                path = source.path.as_str(),
                threads = source.threads,
                backend = meta.backend,
                context_length = meta.context_length as i32,
                byte_limit = rebirth_llm::qwen_chat::BYTE_LIMIT as i32
            )
            .into())
        })
    })))
}

#[extendr]
fn rebirth_chat_turn(ptr: Robj, messages: Robj, max_tokens: i32) -> Robj {
    resolve(catch_unwind(AssertUnwindSafe(|| {
        let handle = checked_handle(&ptr)?;
        handle.run(|model| {
            ChatSource::verify(handle)?;
            let reserve = checked_count(max_tokens, "max_tokens")?;
            let mut size = messages.len();
            inspect_strings(&messages, "history", &mut size)?;
            let input = messages
                .as_str_iter()
                .ok_or_else(|| async_argument("history", "expected a character transcript"))?;
            let turns = rebirth_llm::qwen_chat::messages(input)?;
            let (count, generation) = rebirth_llm::qwen_chat::turn(model, &turns, reserve)?;
            ChatSource::verify(handle)?;
            let prompt_tokens = count as i32;
            match generation {
                None => Ok(list!(ok = true, prompt_tokens = prompt_tokens, overflow = true).into()),
                Some(g) => Ok(list!(
                    ok = true,
                    prompt_tokens = prompt_tokens,
                    overflow = false,
                    text = g.text,
                    finish_reason = g.stop_reason.as_str()
                )
                .into()),
            }
        })
    })))
}

#[cfg(test)]
#[test]
fn changed_source_facts_disable_chat() {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/Cargo.toml");
    let mut before = ChatSource::capture(path, 0).unwrap();
    assert!(before.unchanged());
    before.len += 1;
    assert!(!before.unchanged());
}
