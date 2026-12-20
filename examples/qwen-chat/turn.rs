//! Single-use child of chat.R. The parent pins the executable and GGUF by digest.
use rebirth_llm::{load_with_batch, qwen_chat, BackendKind, ChatMessage, LoadRequest, NativeGuard};
use std::io::{self, Read, Write};

const CONTEXT: u32 = 4096;
const BYTE_LIMIT: usize = 65536;

fn messages(input: &[u8]) -> Result<Vec<ChatMessage>, &'static str> {
    if input.len() > BYTE_LIMIT || !input.ends_with(&[0]) {
        return Err("invalid transcript framing");
    }
    let text = std::str::from_utf8(&input[..input.len() - 1]).map_err(|_| "invalid UTF-8")?;
    qwen_chat::messages(text.split('\0')).map_err(|_| "invalid transcript")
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
    if model.metadata().context_length != CONTEXT {
        return Err("unexpected context".into());
    }
    let (count, generation) = qwen_chat::turn(&model, &turns, max_tokens)?;
    match generation {
        Some(result) => reply(result.stop_reason.as_str(), count, &result.text)?,
        None => reply("overflow", count, "")?,
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use qwen_chat::fits;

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
        assert_eq!(BYTE_LIMIT, qwen_chat::BYTE_LIMIT);
        assert!(fits(41, 8, 49));
        assert!(!fits(41, 8, 48));
        assert!(!fits(41, usize::MAX, 49));
        assert!(!fits(0, 1, 49));
        assert!(!fits(1, 0, 49));
    }
}
