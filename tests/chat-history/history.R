# Test-only state transitions for the proposal in docs/chat-history.md.
# Counts stand in for the native formatter and tokenizer. No model is invoked.
check_text <- function(text) {
  if (!is.character(text) || length(text) != 1L || is.na(text)) stop("Expected one text value.")
}

begin <- function(state, user, prompt_tokens, reserve, context) {
  if (state$closed) stop("History is closed.")
  if (!is.null(state$pending)) stop("A request is busy.")
  check_text(user)
  for (n in list(prompt_tokens, reserve, context)) {
    if (!is.integer(n) || length(n) != 1L || is.na(n) || n < 1L) stop("Invalid token count.")
  }
  if (prompt_tokens > context - reserve) stop("Context overflow.")

  # Identity must change even on an identical retry. Never save this marker.
  state$pending <- list(id = new.env(parent = emptyenv()), user = user, cancelling = FALSE)
  state
}

request_cancel <- function(state) {
  # Only model the branch where the worker accepted cancellation.
  if (is.null(state$pending) || state$closed) stop("No active request.")
  state$pending$cancelling <- TRUE
  state
}

close_history <- function(state) {
  state$closed <- TRUE
  state
}

finish <- function(state, id, outcome, text = NULL) {
  request <- state$pending
  if (is.null(request) || !identical(id, request$id)) stop("Missing or stale completion.")
  complete <- c("stop", "stop_string")
  known <- c(complete, "length", "context_full", "cancelled", "failed")
  if (!is.character(outcome) || length(outcome) != 1L || !outcome %in% known) stop("Unknown outcome.")
  # Drain the request even when its text must be discarded.
  if (!state$closed && !request$cancelling && outcome %in% complete) {
    check_text(text)
    state$turns[[length(state$turns) + 1L]] <- list(user = request$user, assistant = text)
  }
  state["pending"] <- list(NULL)
  state
}
