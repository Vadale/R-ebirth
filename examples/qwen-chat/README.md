# A Qwen2.5 conversation from R

For a model already loaded with `relm::llm()`, use the development package's
[`llm_chat()`](../../docs/chat-history.md) directly. It shares the native turn
implementation below and keeps the model loaded across calls.

This standalone Linux CPU example runs separately from the installed package.
Its saved records are specific to its executable.
You need a UTF-8 R session, GNU `sha256sum`, the project's Rust and C++
build tools, and a trusted local GGUF. Use either of the following
[registered files](../../rebirth/inst/models.csv).

- Qwen2.5 0.5B Instruct Q8_0
- Qwen2.5 1.5B Instruct Q4_K_M

## Run two turns

From the repository root, build once with the locked Rust dependencies.
Cargo may fetch missing crates. The build downloads no model.

```sh
bash examples/qwen-chat/build.sh
export QWEN_GGUF=/path/to/your/registered.gguf
R --vanilla
```

```r
source("examples/qwen-chat/chat.R")
model <- Sys.getenv("QWEN_GGUF")
system_message <- "Answer in one sentence."
chat <- qwen_chat(model, system_message)
first <- chat$ask("Name a fruit.", max_tokens = 64L)
stopifnot(first$committed)
cat(first$text, "\n")

draft <- "What colour can it be?"
second <- chat$ask(draft)
print(second)
```

Each call returns `text`, `finish_reason`, `prompt_tokens` and `committed`.
Only a complete `stop` appends the user and assistant together. A `length`
or `context_full` result contains provisional text. Keep the draft in R
so you can edit it or retry with a different token reserve. Failures raise
`qwen_chat_error` and leave completed turns intact.

The explicit system message matters. [The author comparison](../../docs/chat-history.md)
found different token IDs without it. Use nonempty plain text without
`<|` control markers. The worker verifies the entire native rendering,
counts tokens including the assistant opener and reserves `max_tokens`
(default 256) within 4,096 tokens **before decoding**. Overflow reports
the excess. No messages are silently removed. The transcript and each
worker response also have a 64 KiB transport limit including separators.

## Reopen completed turns

```r
saved <- chat$history()
chat$close()
again <- qwen_chat(model, system_message, history = saved)
```

For persistence use `saveRDS(saved, ...)` and `readRDS(...)` only with
trusted private files. A record contains the system message, completed
pairs and reserves, fixed CPU/greedy settings, a format version and the
SHA-256 digests of the worker and GGUF (including template and tokenizer).
A changed build, model or system message requires a fresh session. Treat
saved text as editable data, without any guarantee of provenance.

The default worker lives under `target/chat-history` or `CARGO_TARGET_DIR`.
Keep the same target when starting R, or pass `worker` explicitly. Run
only a trusted local build. The R parent checks file identities before
and after use and owns a private temporary directory per call. Messages
travel through temporary files, removed when the call unwinds. As with
any local plaintext, a process crash can leave data on disk.

Each synchronous request starts one child, reloads the GGUF and recomputes
the transcript with greedy decoding. There is no live pointer or KV cache
in the record. Long histories cost more. A busy session rejects another
request. The optional `cancelled` predicate is checked before work and
at settlement, for example `cancelled = function() file.exists("CANCEL")`.
A cancellation discards even a late reply. It cannot interrupt a native
decode in progress. Closing the session prevents further submissions
and also discards pending output. Completed history stays readable.

## Verify

The build runs the native unit tests. Ubuntu R release checks session
behavior with a fixture. The last command exercises actual generation,
reopening, the 41-token author case, cancellation, overflow and a prompt
longer than one native batch. Run it manually for each trusted model.

```sh
Rscript --vanilla tests/chat-history/check-session.R
Rscript --vanilla tests/chat-history/check-session-model.R "$QWEN_GGUF"
```
