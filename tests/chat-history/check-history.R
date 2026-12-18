# Ubuntu R release. Executable design examples only, with no model or relm loaded.
source("tests/chat-history/history.R")

reject <- function(expr, expected) {
  result <- tryCatch(force(expr), error = identity)
  stopifnot(inherits(result, "error"), grepl(expected, conditionMessage(result), fixed = TRUE))
}

# Explicit-system Qwen fixture. Counts include the open assistant marker.
empty <- list(turns = list(), pending = NULL, closed = FALSE)
reject(begin(empty, NA_character_, 22L, 10L, 32L), "text")
for (bad in list(0L, -1L, NA_integer_, 1.5, 1:2)) {
  reject(begin(empty, "test", bad, 1L, 32L), "count")
  reject(begin(empty, "test", 1L, bad, 32L), "count")
  reject(begin(empty, "test", 1L, 1L, bad), "count")
}
first <- begin(empty, "Name a fruit.", 22L, 10L, 32L)
reject(begin(first, "Again?", 22L, 10L, 32L), "busy")
stopifnot(!length(first$turns))
one <- finish(first, first$pending$id, "stop", "A pear.")
stopifnot(is.null(one$pending), identical(one$turns, list(
  list(user = "Name a fruit.", assistant = "A pear.")
)))

# One token short, exact fit, a stale completion and a duplicate delivery.
question <- "What colour can it be?"
reject(begin(one, question, 41L, 8L, 48L), "overflow")
reject(begin(one, question, 41L, .Machine$integer.max, 49L), "overflow")
second <- begin(one, question, 41L, 8L, 49L)
reject(finish(second, first$pending$id, "stop", "stale"), "stale")
two <- finish(second, second$pending$id, "stop_string", "Green.")
stopifnot(identical(two$turns[[1]], one$turns[[1]]),
          identical(two$turns[[2]], list(user = question, assistant = "Green.")))
reject(finish(two, second$pending$id, "stop", "duplicate"), "stale")

# An incomplete answer remains outside history, even if it has printable text.
for (reason in c("failed", "cancelled", "length", "context_full")) {
  result <- finish(second, second$pending$id, reason, "partial")
  stopifnot(identical(result, one))
}
reject(finish(second, second$pending$id, "unknown", "bad"), "outcome")
reject(finish(second, second$pending$id, "stop", NA_character_), "text")

# An accepted cancellation blocks resubmission until the worker settles.
waiting <- request_cancel(second)
reject(begin(waiting, question, 41L, 8L, 49L), "busy")
stopifnot(identical(finish(waiting, waiting$pending$id, "stop", "late"), one))
recovered <- finish(waiting, waiting$pending$id, "cancelled")
retry <- begin(recovered, waiting$pending$user, 41L, 8L, 49L)
reject(finish(retry, waiting$pending$id, "stop", "stale"), "stale")
stopifnot(identical(finish(retry, retry$pending$id, "stop", "Green."), two))

closed <- close_history(second)
reject(begin(closed, question, 41L, 8L, 49L), "closed")
settled <- finish(closed, second$pending$id, "stop", "late")
stopifnot(is.null(settled$pending), settled$closed, identical(settled$turns, one$turns))
stopifnot(identical(close_history(settled), settled))
cat("Chat history design checks passed.\n")
