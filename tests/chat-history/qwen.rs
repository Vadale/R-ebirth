//! [MODEL] Text formatting only. Run through check-model.sh on Linux CPU.
//! Reference text and zero-based IDs from the two pinned author tokenizers
//! (see docs/chat-history.md). Each full author sequence is a prefix plus a body.
use rebirth_llm::{load, BackendKind, ChatMessage, LoadRequest};

const EXPLICIT: &str = "<|im_start|>system\nAnswer in one sentence.<|im_end|>\n";
const DEFAULT: &str = "<|im_start|>system\nYou are Qwen, created by Alibaba Cloud. You are a helpful assistant.<|im_end|>\n";
const EXPLICIT_IDS: &[i32] = &[151644, 8948, 198, 16141, 304, 825, 11652, 13, 151645, 198];
const DEFAULT_IDS: &[i32] = &[
    151644, 8948, 198, 2610, 525, 1207, 16948, 11, 3465, 553, 54364, 14817, 13, 1446, 525, 264,
    10950, 17847, 13, 151645, 198,
];
const FIRST: &str = "<|im_start|>user\nName a fruit.<|im_end|>\n<|im_start|>assistant\n";
const SECOND: &str = "A pear.<|im_end|>\n<|im_start|>user\nWhat colour can it be?<|im_end|>\n<|im_start|>assistant\n";
const BODY_IDS: &[i32] = &[
    151644, 872, 198, 675, 264, 13779, 13, 151645, 198, 151644, 77091, 198, 32, 37690, 13, 151645,
    198, 151644, 872, 198, 3838, 12463, 646, 432, 387, 30, 151645, 198, 151644, 77091, 198,
];

fn main() {
    let model = load(LoadRequest {
        path: std::env::args_os().nth(1).expect("GGUF path").into(),
        context_length: 512,
        gpu_layers: None,
        backend: BackendKind::Cpu,
        mmap: true,
        projector: None,
        threads: None,
    })
    .expect("load pinned Qwen2.5");
    assert_eq!(model.metadata().architecture, "qwen2");
    let turns = [
        ChatMessage {
            role: "system".into(),
            content: "Answer in one sentence.".into(),
        },
        ChatMessage::user("Name a fruit."),
        ChatMessage {
            role: "assistant".into(),
            content: "A pear.".into(),
        },
        ChatMessage::user("What colour can it be?"),
    ];
    for (end, body, ids) in [
        (2, FIRST.to_owned(), &BODY_IDS[..12]),
        (4, FIRST.to_owned() + SECOND, BODY_IDS),
    ] {
        for (start, prefix, prefix_ids) in [(0, EXPLICIT, EXPLICIT_IDS), (1, DEFAULT, DEFAULT_IDS)]
        {
            let author = prefix.to_owned() + &body;
            let expected = [prefix_ids, ids].concat();
            let prompt = model.apply_chat_template(&turns[start..end], true).unwrap();
            assert!(!prompt.add_special);
            let actual = model
                .encode(&prompt.text, prompt.add_special, true)
                .unwrap()
                .ids;
            // Isolate a rendering difference from a vocabulary or parsing difference.
            assert_eq!(model.encode(&author, false, true).unwrap().ids, expected);
            if start == 0 {
                assert_eq!(prompt.text, author);
                assert_eq!(actual, expected);
            } else {
                // Preserve the known gap until an explicit compatibility decision.
                assert_eq!(prompt.text, body);
                assert_eq!(actual, ids);
                assert_ne!(actual, expected);
            }
            println!(
                "turns={} explicit_system={} native={} author={}",
                end / 2,
                start == 0,
                actual.len(),
                expected.len()
            );
        }
    }
}
