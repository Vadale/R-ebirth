# Source without side effects. Provide one trusted registered local model.
run_example <- function(model_path, expected_sha256) {
  stopifnot(identical(unname(tools::sha256sum(model_path)), expected_sha256))
  m <- relm::llm(model_path, backend = "cpu", context_length = 512L)
  on.exit(close(m))
  instruction <- "Answer in one sentence."
  first <- relm::llm_chat(m, "Name a fruit.", instruction, max_tokens = 64L)
  stopifnot(first$finish_reason == "stop")
  second <- relm::llm_chat(m, "What colour can it be?", instruction,
                          history = first$history, max_tokens = 64L)
  stopifnot(second$finish_reason == "stop", length(second$history$turns) == 2L)
  second
}

usage_check <- function() {
  error <- tryCatch(relm::llm_chat(NULL, "Name a fruit.", "Be precise."), error = identity)
  stopifnot(inherits(error, "relm_error_argument"))
  class(error)[1L]
}
