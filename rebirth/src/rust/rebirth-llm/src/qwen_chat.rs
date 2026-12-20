//! Explicit-system text turns for the two verified Qwen2.5 Instruct GGUFs.
//! The calling adapter verifies the registry digest before entry.
use crate::{ChatMessage, GenerateParams, Generation, LoadedModel, NativeGuard, RebirthError};

pub const BYTE_LIMIT: usize = 65536;

fn invalid(reason: &str) -> RebirthError {
    RebirthError::Argument {
        argument: "history".into(),
        reason: reason.into(),
    }
}

/// System, zero or more completed pairs, then the pending user message.
/// Roles are positional and cannot be supplied by an individual message.
pub fn messages<'a>(
    input: impl Iterator<Item = &'a str>,
) -> Result<Vec<ChatMessage>, RebirthError> {
    let mut turns = Vec::new();
    let mut remaining = BYTE_LIMIT;
    for (i, content) in input.enumerate() {
        if content.len() >= remaining
            || content.trim().is_empty()
            || content.contains("<|")
            || content.contains('\0')
        {
            return Err(invalid("invalid or oversized chat message"));
        }
        remaining -= content.len() + 1;
        let role = match i {
            0 => "system",
            n if n % 2 == 1 => "user",
            _ => "assistant",
        };
        turns.push(ChatMessage {
            role: role.into(),
            content: content.into(),
        });
    }
    if turns.is_empty() || turns.len() % 2 != 0 {
        return Err(invalid(
            "expected an explicit system and a final user message",
        ));
    }
    Ok(turns)
}

pub fn fits(tokens: usize, reserve: usize, capacity: usize) -> bool {
    reserve > 0 && reserve <= capacity && tokens > 0 && tokens <= capacity - reserve
}

/// Return the exact prompt count and no generation if the reserve cannot fit.
pub fn turn(
    model: &LoadedModel,
    turns: &[ChatMessage],
    max_tokens: usize,
) -> Result<(usize, Option<Generation>), RebirthError> {
    let _native = NativeGuard::try_acquire("llm_chat")?;
    let meta = model.metadata();
    if meta.architecture != "qwen2" || model.chat_template().is_none() {
        return Err(invalid("expected Qwen2.5 with an embedded template"));
    }
    let prompt = model.apply_chat_template(turns, true)?;
    // Verify the whole rendering. Only the native text goes into the tokenizer.
    let mut expected = String::new();
    for message in turns {
        expected.push_str(&format!(
            "<|im_start|>{}\n{}<|im_end|>\n",
            message.role, message.content
        ));
    }
    expected.push_str("<|im_start|>assistant\n");
    if prompt.add_special || prompt.text != expected {
        return Err(invalid("unexpected Qwen2.5 template rendering"));
    }
    let ids = model.encode(&prompt.text, prompt.add_special, true)?.ids;
    if !fits(ids.len(), max_tokens, meta.context_length as usize) {
        return Ok((ids.len(), None));
    }
    let result = model.generate(
        &ids,
        &GenerateParams {
            max_tokens,
            temperature: 0.0,
            top_p: 1.0,
            seed: 1,
            stop: Vec::new(),
        },
    )?;
    if result.text.contains('\0') || result.text.len() > BYTE_LIMIT {
        return Err(RebirthError::Generation {
            reason: "unrepresentable chat response".into(),
        });
    }
    Ok((ids.len(), Some(result)))
}
