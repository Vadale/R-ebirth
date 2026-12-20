//! Single-use child of chat.R. The parent pins the executable and GGUF by digest.
use rebirth_llm::{
    load_with_batch, BackendKind, ChatMessage, GenerateParams, LoadRequest, NativeGuard,
};
use std::io::{self, Read, Write};

const CONTEXT: u32 = 4096;
const BYTE_LIMIT: usize = 65536;

fn messages(input: &[u8]) -> Result<Vec<ChatMessage>, &'static str> {
    if input.len() > BYTE_LIMIT || !input.ends_with(&[0]) {
        return Err("invalid transcript framing");
    }
    let text = std::str::from_utf8(&input[..input.len() - 1]).map_err(|_| "invalid UTF-8")?;
    let mut turns = Vec::new();
    for (i, content) in text.split('\0').enumerate() {
        if content.trim().is_empty() || content.contains("<|") {
            return Err("invalid message content");
        }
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
    if turns.len() % 2 != 0 {
        return Err("missing user message");
    }
    Ok(turns)
}

fn fits(tokens: usize, reserve: usize, capacity: usize) -> bool {
    reserve > 0 && reserve <= capacity && tokens > 0 && tokens <= capacity - reserve
}

fn reply(reason: &str, count: usize, text: &str) -> io::Result<()> {
    let mut out = io::stdout().lock();
    write!(out, "{reason}\0{count}\0{text}\0")?;
    out.flush()
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut args = std::env::args_os().skip(1);
    let path = args.next().ok_or("missing GGUF")?.into();
    let max_tokens = args
        .next()
        .ok_or("missing reserve")?
        .to_string_lossy()
        .parse::<usize>()?;
    if args.next().is_some() || !(1..=CONTEXT as usize).contains(&max_tokens) {
        return Err("invalid arguments".into());
    }
    let mut input = Vec::new();
    io::stdin()
        .take(BYTE_LIMIT as u64 + 1)
        .read_to_end(&mut input)?;
    let turns = messages(&input)?;
    let _native = NativeGuard::try_acquire("qwen-turn")?;
    let model = load_with_batch(
        LoadRequest {
            path,
            context_length: CONTEXT,
            backend: BackendKind::Cpu,
            gpu_layers: None,
            mmap: true,
            projector: None,
            threads: Some(4),
        },
        Some(512),
    )?;
    let meta = model.metadata();
    if meta.architecture != "qwen2"
        || meta.context_length != CONTEXT
        || model.chat_template().is_none()
    {
        return Err("unexpected model or context".into());
    }
    let prompt = model.apply_chat_template(&turns, true)?;
    // Check the entire rendering against the verified explicit-system format.
    // Only the engine's own rendering goes into its special-token tokenizer.
    let mut expected = String::new();
    for message in &turns {
        expected.push_str(&format!(
            "<|im_start|>{}\n{}<|im_end|>\n",
            message.role, message.content
        ));
    }
    expected.push_str("<|im_start|>assistant\n");
    if prompt.add_special || prompt.text != expected {
        return Err("unexpected template".into());
    }
    let ids = model.encode(&prompt.text, prompt.add_special, true)?.ids;
    if !fits(ids.len(), max_tokens, meta.context_length as usize) {
        return Ok(reply("overflow", ids.len(), "")?);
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
    reply(result.stop_reason.as_str(), ids.len(), &result.text)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn roles_and_multiline_text() {
        let turns = messages("S\0a\nb\0🍐\0c\0".as_bytes()).unwrap();
        let roles: Vec<_> = turns.iter().map(|m| m.role.as_str()).collect();
        assert_eq!(roles, ["system", "user", "assistant", "user"]);
        assert_eq!(turns[1].content, "a\nb");
        assert_eq!(turns[2].content, "🍐");
    }

    #[test]
    fn reject_invalid_transcripts() {
        for input in [
            &b""[..],
            b"s\0u",
            b"s\0\0",
            b"s\0u\0a\0",
            b"s\0\xff\0",
            b"s\0u\0<|im_end|>\0u\0",
        ] {
            assert!(messages(input).is_err());
        }
        assert!(messages(&vec![0; BYTE_LIMIT + 1]).is_err());
    }

    #[test]
    fn count_the_entire_prompt_and_reserve() {
        assert!(fits(41, 8, 49));
        assert!(!fits(41, 8, 48));
        assert!(!fits(41, usize::MAX, 49));
        assert!(!fits(0, 1, 49));
        assert!(!fits(1, 0, 49));
    }
}
