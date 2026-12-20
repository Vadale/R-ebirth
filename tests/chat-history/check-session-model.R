# [MODEL] Manual, trusted local Qwen2.5 only. Build the worker first.
source("examples/qwen-chat/chat.R")
args <- commandArgs(TRUE)
stopifnot(length(args) == 1L)
system_message <- "Answer in one sentence."
open <- function(history = NULL) qwen_chat(args[1], system_message, history)

turn <- function(session, user, reserve = 64L, ...) {
  elapsed <- system.time(result <- session$ask(user, reserve, ...))[["elapsed"]]
  cat(sprintf("turns=%d prompt=%d reserve=%d finish=%s elapsed=%.3fs\n",
              length(session$history()$turns), result$prompt_tokens, reserve,
              result$finish_reason, elapsed))
  result
}

chat <- open()
cat(chat$history()$model, "\n")
first <- turn(chat, "Name a fruit.")
stopifnot(first$committed, first$prompt_tokens == 22L)
one <- chat$history()
reopened <- open(unserialize(serialize(one, NULL)))
question <- "What colour can it be?"
second <- turn(reopened, question)
stopifnot(second$committed, second$prompt_tokens > first$prompt_tokens,
          identical(reopened$history()$turns[[1]], one$turns[[1]]),
          identical(reopened$history()$turns[[2]]$assistant, second$text))

# Use the fixed author fixture for exact counts, regardless of the sampled fruit.
one$turns[[1]]$assistant <- "A pear."
fixture <- open(one)
partial <- turn(fixture, question, 1L)
stopifnot(partial$finish_reason == "length", !partial$committed,
          partial$prompt_tokens == 41L, identical(fixture$history(), one))
overflow <- tryCatch(fixture$ask(question, 4096L - 41L + 1L), qwen_chat_error = identity)
stopifnot(inherits(overflow, "qwen_chat_error"),
          startsWith(conditionMessage(overflow), "Context overflow by 1 token"),
          identical(fixture$history(), one))
cat(conditionMessage(overflow), "\n")
polls <- 0L
cancel <- function() {
  polls <<- polls + 1L
  polls == 2L
}
late <- turn(fixture, question, cancelled = cancel)
stopifnot(late$finish_reason == "cancelled", !late$committed, is.null(late$text),
          identical(fixture$history(), one))
retry <- turn(fixture, question)
stopifnot(retry$committed, retry$prompt_tokens == 41L)

# Exercise the shared chunked ingest with more than one 512-token batch.
long <- turn(reopened, paste0(strrep(" x", 560L), "\nName a fruit."), 4L)
stopifnot(long$prompt_tokens > 512L)
cat("Qwen chat model checks passed.\n")
