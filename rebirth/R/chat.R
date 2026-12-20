#' Continue a Qwen2.5 conversation
#'
#' Generate one reply synchronously. Each call recomputes the complete
#' transcript with greedy decoding and the model's own chat template.
#'
#' @param m An unmodified CPU [llm()] text handle for a registered Qwen2.5
#'   Instruct GGUF (0.5B Q8_0 or 1.5B Q4_K_M).
#' @param prompt One nonblank user message.
#' @param system One explicit nonblank system message, unchanged across turns.
#' @param history `NULL` for the first turn or the previous result's `history`.
#' @param max_tokens Positive whole number of tokens reserved for the reply.
#' @return A list with `text`, `finish_reason` and `history`. Only `"stop"`
#'   appends a completed pair. With `"length"` or `"context_full"`, text is
#'   provisional and the input history is returned unchanged.
#' @details Use plain text without `<|` control markers. The transcript limit
#'   is 64 KiB including one separator per message. The full prompt plus the
#'   reserve must fit the context or a `relm_error_context_overflow` is raised
#'   before generation. No earlier text is silently removed.
#'
#'   Keep the model file unchanged and available. File checks and full replay
#'   cost time on every call. Save only the returned history with [saveRDS()].
#'   Reopening checks the model, native build, system, context and requested
#'   threads (zero denotes the default). Runtime thread caps can still apply.
#'   History is editable plain data. It contains no handle or native cache.
#'   Keep the draft to retry after an error, interruption or incomplete reply.
#' @seealso [llm_generate()] for independent prompts.
#' @examples
#' \dontrun{
#' m <- llm("qwen2.5-0.5b-instruct-q8_0.gguf", backend = "cpu")
#' instruction <- "Answer in one sentence."
#' a <- llm_chat(m, "Name a fruit.", instruction)
#' if (a$finish_reason == "stop") {
#'   b <- llm_chat(m, "What colour can it be?", instruction, a$history)
#'   print(b$text)
#' }
#' close(m)
#' }
#' @export
llm_chat <- function(m, prompt, system, history = NULL, max_tokens = 256L) {
  validate_llm(m)
  if (missing(prompt)) abort_argument("prompt", "Supply the pending user message.")
  if (missing(system)) abort_argument("system", "Supply the explicit system message.")
  user <- chat_text(prompt, "prompt")
  instruction <- chat_text(system, "system")
  reserve <- chat_limit(max_tokens, "max_tokens")
  source <- relm_check(rebirth_chat_source(m$ptr))
  empty <- chat_record(source, instruction)
  record <- if (is.null(history)) empty else history
  messages <- chat_transcript(record, empty, user, source$byte_limit)
  reply <- relm_check(rebirth_chat_turn(m$ptr, messages, reserve))
  if (reply$overflow) {
    excess <- as.double(reply$prompt_tokens) + reserve - source$context_length
    relm_abort("relm_error_context_overflow",
      sprintf("Prompt and reply reserve exceed the context by %.0f token(s). Reduce max_tokens or start a shorter history.", excess),
      list(prompt_tokens = reply$prompt_tokens, max_tokens = reserve,
           context_length = source$context_length, overflow = excess))
  }
  if (identical(reply$finish_reason, "stop")) {
    assistant <- chat_text(reply$text, "assistant")
    chat_size(c(messages, assistant), source$byte_limit)
    record$turns[[length(record$turns) + 1L]] <- list(
      user = user, assistant = assistant, max_tokens = reserve
    )
    history <- record
  }
  list(text = reply$text, finish_reason = reply$finish_reason, history = history)
}

chat_text <- function(x, argument) {
  if (!is.character(x) || !is.null(attributes(x)) || length(x) != 1L ||
      is.na(x) || Encoding(x) == "bytes" || !validEnc(x) ||
      !nzchar(trimws(enc2utf8(x), whitespace = "[\\h\\v]")) || grepl("<|", x, fixed = TRUE)) {
    message <- "Expected one nonblank text value without control markers."
    if (argument == "assistant") relm_abort("relm_error_generation", message)
    abort_argument(argument, message)
  }
  enc2utf8(x)
}

chat_limit <- function(x, argument) {
  if (!is.null(attributes(x)) || !is_count(x) || x < 1L || x > .Machine$integer.max) {
    abort_argument(argument, "Expected a positive whole response reserve.")
  }
  as.integer(x)
}

chat_record <- function(source, system) {
  registry <- model_registry()
  aliases <- c("qwen2.5-0.5b-instruct-q8_0", "qwen2.5-1.5b-instruct-q4_k_m")
  hashes <- c(unname(tools::sha256sum(source$path)), .relm_state$chat_build)
  model <- registry$alias[registry$alias %in% aliases & registry$sha256 == hashes[1L]]
  if (length(hashes) != 2L || anyNA(hashes) || length(model) != 1L) {
    abort_argument("m", "Use a registered Qwen2.5 Instruct GGUF with a verifiable relm build.")
  }
  list(version = 1L, model = model, gguf_sha256 = hashes[1L], build_sha256 = hashes[2L],
       system = system, backend = source$backend, context_length = source$context_length,
       requested_threads = source$threads, sampling = "greedy", turns = list())
}

chat_size <- function(messages, limit) {
  if (sum(nchar(messages, type = "bytes") + 1) > limit) {
    abort_argument("history", "The complete chat transcript exceeds 64 KiB.")
  }
}

chat_transcript <- function(record, empty, user, limit) {
  invalid <- function() abort_argument("history", "Incompatible or invalid chat history.")
  if (!is.list(record) || !identical(names(record), names(empty)) || is.object(record)) invalid()
  turns <- record$turns
  if (!is.list(turns) || !is.null(attributes(turns)) ||
      length(turns) > empty$context_length) invalid()
  empty$turns <- turns
  if (!identical(record, empty)) invalid()
  pairs <- lapply(turns, function(pair) {
    if (!is.list(pair) || is.object(pair) ||
        !identical(names(pair), c("user", "assistant", "max_tokens"))) invalid()
    expected <- list(user = chat_text(pair$user, "history"),
                     assistant = chat_text(pair$assistant, "history"),
                     max_tokens = chat_limit(pair$max_tokens, "history"))
    if (!identical(pair, expected)) invalid()
    c(expected$user, expected$assistant)
  })
  messages <- c(empty$system, unlist(pairs, use.names = FALSE), user)
  chat_size(messages, limit)
  messages
}
