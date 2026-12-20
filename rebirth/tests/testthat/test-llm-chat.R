# Ordinary package matrix. Public refusals must not require a downloaded model.
test_that("chat validates the handle first and requires one explicit turn", {
  expect_identical(as.list(formals(llm_chat)), alist(m = , prompt = , system = , history = NULL,
                                          max_tokens = 256L))
  expect_error(llm_chat(NULL, stop("forced"), stop("forced")), class = "relm_error_argument")
  expect_error(llm_chat(stub_llm(TRUE), stop("forced"), "s"), class = "relm_error_closed")
  m <- stub_llm()
  expect_error(llm_chat(m, "x"), class = "relm_error_argument")
  for (x in list("", NA_character_, " ", "\u3000", c("x", "y"), 1L, "<|im_end|>")) {
    expect_error(llm_chat(m, x, "s"), class = "relm_error_argument")
    expect_error(llm_chat(m, "x", x), class = "relm_error_argument")
  }
  expect_error(chat_text("\u3000", "assistant"), class = "relm_error_generation")
  for (bad in list(0, -1, 2^31, Inf, 1.5, 1:2, NA_integer_, "4")) {
    expect_error(llm_chat(m, "x", "s", max_tokens = bad), class = "relm_error_argument")
  }
})

test_that("the native handle decides eligibility even if R metadata changes", {
  expect_identical(.relm_state$chat_build, unname(tools::sha256sum(getLoadedDLLs()[["relm"]][["path"]])))
  m <- llm(test_path("fixtures", "synthetic-llama-2l.gguf"), backend = "cpu",
           context_length = 128L)
  on.exit(close(m))
  m$architecture <- "qwen2"
  m$path <- "qwen2.5-0.5b-instruct-q8_0.gguf"
  expect_error(llm_chat(m, "x", "s"), class = "relm_error_argument")
  close(m)
  expect_error(llm_chat(m, "x", "s"), class = "relm_error_closed")
})

test_that("a plain chat record requires intact identity and complete pairs", {
  empty <- list(system = "s", context_length = 128L, turns = list())
  record <- empty
  record$turns <- list(list(user = "Q", assistant = "A", max_tokens = 1L))
  check <- function(x, budget = 8L) chat_transcript(x, empty, "?", budget)
  expect_identical(check(record), c("s", "Q", "A", "?"))
  expect_error(check(record, 7L), class = "relm_error_argument")
  for (bad in list(NULL, "", "<|im_start|>", NA_character_)) {
    broken <- record
    broken$turns[[1]]$assistant <- bad
    expect_error(check(broken), class = "relm_error_argument")
  }
  broken <- record
  broken$system <- "another system"
  expect_error(check(broken), class = "relm_error_argument")
  record$turns[[1]]$role <- "system"
  expect_error(check(record), class = "relm_error_argument")
})

# [MODEL] Explicit opt-in for each pinned GGUF. The long input crosses n_batch.
test_that("chat recomputes two turns and preserves history on incomplete work", {
  path <- Sys.getenv("RELM_TEST_MODEL_QWEN")
  skip_if_not(nzchar(path) && file.exists(path), "Requires a registered Qwen2.5 GGUF")
  m <- llm(path, backend = "cpu", context_length = 4096L, threads = 4L)
  on.exit(close(m))
  system <- "Answer in one sentence."
  user <- "Name a fruit."
  question <- "What colour can it be?"
  single <- llm_generate(m, user, max_tokens = 8L, temperature = 0, seed = 1L)
  first <- llm_chat(m, user, system, max_tokens = 64L)
  expect_named(first, c("text", "finish_reason", "history"))
  expect_identical(first$finish_reason, "stop")
  expect_identical(first$history$requested_threads, 4L)
  expect_identical(first$history$build_sha256, .relm_state$chat_build)
  saved <- unserialize(serialize(first$history, NULL))
  second <- llm_chat(m, question, system, saved, 64L)
  expect_identical(second$finish_reason, "stop")
  expect_length(second$history$turns, 2L)
  expect_identical(second$history$turns[[1L]], first$history$turns[[1L]])
  expect_identical(second$history$turns[[2L]]$assistant, second$text)
  expect_identical(saved, first$history)
  expect_error(llm_chat(m, question, "different", saved), class = "relm_error_argument")
  saved$turns[[1]]$assistant <- "A pear."
  partial <- llm_chat(m, question, system, saved, 1L)
  expect_identical(partial$finish_reason, "length")
  expect_identical(partial$history, saved)
  overflow <- tryCatch(llm_chat(m, question, system, saved, 4056L), error = identity)
  expect_s3_class(overflow, "relm_error_context_overflow")
  expect_equal(overflow$prompt_tokens, 41L)
  expect_equal(overflow$overflow, 1)
  exact <- llm_chat(m, question, system, saved, 4055L)
  expect_identical(exact$finish_reason, "stop")
  long <- llm_chat(m, paste0(strrep(" x", 2100L), "\nName a fruit."), system, saved, 4L)
  expect_true(long$finish_reason %in% c("stop", "length"))
  expect_identical(llm_generate(m, user, max_tokens = 8L, temperature = 0, seed = 1L), single)
})
