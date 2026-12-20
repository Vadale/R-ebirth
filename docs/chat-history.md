# Chat templates and conversation history

## Current package behavior

`llm_generate(m, c("Name a fruit.", "What colour can it be?"))` submits
two independent prompts. The second prompt cannot refer back to the first
answer. With `chat = TRUE`, the engine supplies one user message and opens
the assistant turn. The package function has no system role or session argument.
With `chat = FALSE`, literal turn markers are tokenized as raw text.
Concatenating messages that way can change the token sequence.

For a scriptable conversation on Linux CPU, see the
[Qwen2.5 session example](../examples/qwen-chat/README.md). It requires an
explicit system message, checks a local GGUF against the registry and uses
the existing native engine separately from the installed R package.

| Formatter | Verified scope | Limit |
| --- | --- | --- |
| Qwen2.5 Instruct 0.5B Q8_0 and 1.5B Q4_K_M | Native text and token IDs below | The author inserts a default system message when none is supplied. The detected ChatML formatter omits it. |
| [Modern Qwen and Gemma](../rebirth/src/rust/rebirth-llm/tests/fixtures/modern-chat/README.md) | Five pinned spellings, 120 single-user cases including ordinary and schema openers | These formatters reject message histories. Thinking, channel markers and BOS depend on the exact template. |
| [Spark-X2.5](../rebirth/src/rust/rebirth-llm/tests/fixtures/spark/README.md) | Ten single-user cases for both official spellings | Single user only. Schema chat uses the non-thinking opener. |
| Other embedded templates and architecture fallbacks | Existing recognition and refusal tests | A successful single prompt establishes no multi-turn contract. |

These checks cover text. They do not assess image prompts, tools, generated
answer quality or unrestricted Jinja support.

### Reproduce the Qwen2.5 comparison

The [native probe](../tests/chat-history/qwen.rs) calls the existing Rust
formatter and tokenizer directly. At turn one the user asks “Name a fruit.”
At turn two the transcript includes the assistant reply “A pear.” and the
question “What colour can it be?” Both end with an open assistant
marker. The explicit system message is “Answer in one sentence.”

| Input | Native tokens | Author tokens | Exact UTF-8 and ID match |
| --- | ---: | ---: | --- |
| One turn, explicit system | 22 | 22 | Yes |
| One turn, system omitted | 12 | 33 | No |
| Two turns, explicit system | 41 | 41 | Yes |
| Two turns, system omitted | 31 | 52 | No |

Both registered GGUFs gave these results on Linux CPU. The native tokenizer
reproduced every author ID when given the author-rendered text. All four
mismatches across the two models are exactly the missing 21-token prefix.
The check preserves that known difference. Inserting a system message by
default would change existing inputs, token budgets and potentially outputs.

The author references are [Qwen2.5 0.5B](https://huggingface.co/Qwen/Qwen2.5-0.5B-Instruct/tree/7ae557604adf67be50417f59c2c2f167def9a775)
and [Qwen2.5 1.5B](https://huggingface.co/Qwen/Qwen2.5-1.5B-Instruct/tree/989aa7980e4cf806f80c7fef2b1adb7bc71aa306).
The two snapshots have identical SHA-256 digests for each of the following files.

- `tokenizer_config.json` — `5b5d4f65d0acd3b2d56a35b56d374a36cbc1c8fa5cf3b3febbbfabf22f359583`
- `tokenizer.json` — `c0382117ea329cdf097041132f6d735924b697924d6f6fc3945713e96ce87539`

The independent reference used Jinja2 3.1.6's immutable sandbox with
`trim_blocks` and `lstrip_blocks` enabled, `tools=None` and
`add_generation_prompt=True`. Tokenizers 0.22.2 encoded that text with
`add_special_tokens=False`. The probe compares the entire zero-based ID
sequence, including the assistant opener, before any R index conversion.

From the repository root, run the model-free checks and optionally the
manual [model check](../tests/chat-history/check-model.sh) with a trusted
local GGUF. The latter builds the Rust library using Cargo and checks the
file against the model registry before and after use. It generates no reply.

```sh
Rscript --vanilla tests/chat-history/check-history.R
bash tests/chat-history/check-model.sh "$QWEN_05B_GGUF"
bash tests/chat-history/check-model.sh "$QWEN_15B_GGUF"
```

## History contract and scope

The example implements the synchronous text subset of this design. It checks
for cancellation at request boundaries. Asynchronous cancellation, streaming
and a public package session API remain outside that example.

Start with a verified explicit system message on one pinned Qwen2.5 template.
Refuse ambiguous defaults, unsupported roles and unverified templates.
Reject literal control markers in message content until their handling
is verified, including any assistant text reused on a later turn.
Preserve existing single-prompt and raw generation independently.

1. Keep a versioned record of model, template, tokenizer and build identity,
   the system text, effective settings and an ordered list of completed
   user/assistant pairs. Keep a caller-owned draft separate from committed
   history so it remains available if a request fails. A session
   owns at most one active request, identified afresh even on a retry.
2. Before submission render the full history, new user message and assistant
   opener together. Apply the verified special-token policy once. Admit only
   when the resulting token count fits in the effective context minus the
   requested response reserve. A 41-token prompt with eight reserved tokens
   fits 49 slots and fails at 48. Report the excess before decoding. Never
   drop, summarize or truncate earlier turns silently.
3. Recompute the transcript for each turn using the existing chunked ingest
   path. Keep the process-wide native execution permit through collection.
   A busy handle cannot start another operation. Recomputing text under
   current settings cannot reproduce earlier dynamic steering or native KV.
4. Commit both messages together only after the matching operation resolves
   successfully with final text and an accepted finish reason. Treat stream
   updates as provisional. A prompt-end event alone cannot establish that
   the whole operation succeeded. The example reads the native
   terminal reason directly. A returned string alone would be insufficient.

| Event | Proposed result |
| --- | --- |
| Successful `stop` or `stop_string` | Append one pair with final text. Reject duplicate or stale completions. |
| Failure, cancellation, `length` or `context_full` | Keep committed turns unchanged. The caller can edit, discard or resubmit the original draft with a fresh request identity. |
| Accepted cancellation | Stay busy until settlement. Discard any late text. If cancellation was refused, follow the actual terminal result. |
| Close | Reject new submissions immediately. Drain pending work without committing it. Respect existing cancellation and deferred native cleanup rules. |

Save only on request, with plain data and completed turns. Keep pointers,
promises, in-flight identities and KV out of the saved record. On reopening,
validate identity and settings before recomputation. Require an explicit
new experiment on mismatch. Measure full-history latency before considering
a cache.

The [base R scenarios](../tests/chat-history/check-history.R) exercise a
[test-only state model](../tests/chat-history/history.R) with supplied counts
and outcomes. They simulate admission and settlement. They cannot establish
native cancellation timing, live resource usage or session support.
