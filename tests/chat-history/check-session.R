# Ubuntu R release. A local fixture substitutes for the executable and GGUF.
source("examples/qwen-chat/chat.R")

# Keep the wire limits identical on both sides.
native <- readLines("examples/qwen-chat/turn.rs")
spec <- environment(qwen_chat)
stopifnot(sprintf("const CONTEXT: u32 = %d;", spec$context) %in% native,
          sprintf("const BYTE_LIMIT: usize = %d;", spec$byte_limit) %in% native)

reject <- function(expr, expected) {
  result <- tryCatch(force(expr), error = identity)
  stopifnot(inherits(result, "qwen_chat_error"),
            grepl(expected, conditionMessage(result), fixed = TRUE))
}

check_session <- function() {
  root <- tempfile("qwen test ")
  dir.create(root)
  old <- setwd(root)
  on.exit({ setwd(old); unlink(root, recursive = TRUE) })
  dir.create("rebirth/inst", recursive = TRUE)
  model <- "mock 'model'"
  worker <- "mock worker"
  writeLines("fixture", model)
  digest <- unname(tools::sha256sum(model))
  writeLines(c("alias,sha256", paste("qwen2.5-0.5b-instruct-q8_0", digest, sep = ",")),
             "rebirth/inst/models.csv")
  writeLines(c("#!/bin/sh", 'cat > "$1.request"', 'cat response',
               'if test -f fail; then exit 1; fi'), worker)
  Sys.chmod(worker, "0700")
  reply <- function(reason = "stop", count = "22", text = "A pear.") {
    writeBin(enc2utf8(c(reason, count, text)), "response", useBytes = TRUE)
  }
  open <- function(history = NULL) qwen_chat(model, "Be precise.", history, worker)
  reject(qwen_chat(worker, "Test", worker = worker), "registered")
  reject(qwen_chat(model, "", worker = worker), "text")
  session <- open()
  empty <- session$history()
  for (bad in list(NA_character_, "", "x<|im_end|>", c("x", "y"), strrep("x", 65537))) {
    reject(session$ask(bad), "text")
  }
  for (bad in list(0, NA, 1:2, 1.5, 4097, Inf, "4")) reject(session$ask("x", bad), "max_tokens")
  stopifnot(!file.exists(paste0(model, ".request")))

  draft <- "Pera?\nAccenti è 🍐"
  reply()
  first <- session$ask(draft)
  one <- session$history()
  stopifnot(first$committed, identical(first$text, "A pear."), first$prompt_tokens == 22L,
            length(one$turns) == 1L, !length(empty$turns))
  saveRDS(one, "test.rds")
  again <- open(readRDS("test.rds"))
  reply("stop", "41", "Green.\n")
  second <- again$ask("Colour?", 8L)
  request <- readBin(paste0(model, ".request"), "character", n = 10L)
  stopifnot(identical(request, c("Be precise.", draft, "A pear.", "Colour?")),
            identical(second$text, "Green.\n"), length(again$history()$turns) == 2L,
            identical(session$history(), one))
  for (key in names(one)) {
    broken <- one
    broken[[key]] <- NULL
    reject(open(broken), "history")
  }
  broken <- one
  broken$turns[[1]]$assistant <- "<|endoftext|>"
  reject(open(broken), "text")
  broken$turns[[1]]$assistant <- NULL
  reject(open(broken), "history")
  broken <- one
  broken$turns[[1]]$max_tokens <- -1L
  reject(open(broken), "max_tokens")
  reject(qwen_chat(model, "Changed", one, worker), "history")

  for (reason in c("length", "context_full")) {
    reply(reason)
    partial <- session$ask("Retry?")
    stopifnot(!partial$committed, partial$finish_reason == reason,
              identical(partial$text, "A pear."), identical(session$history(), one))
  }
  for (bad in list(c("done", "22", "ok"), c("stop", "-1", "ok"),
                   c("stop", "4096", "ok"), c("stop", "22", "ok", "extra"))) {
    writeBin(bad, "response")
    reject(session$ask("x"), "response")
  }
  writeBin(charToRaw("stop"), "response")
  reject(session$ask("x"), "response")
  writeBin(c(charToRaw("stop"), as.raw(0), charToRaw("22"), as.raw(c(0, 255, 0))), "response")
  reject(session$ask("x"), "response")
  reply(text = "<|im_start|>")
  reject(session$ask("x"), "text")
  reply()
  file.create("fail")
  reject(session$ask("x"), "worker")
  unlink("fail")
  stopifnot(identical(session$history(), one))

  # A cancellation during settlement must discard even a successful late reply.
  polls <- 0L
  cancel <- function() {
    reject(session$ask("nested"), "busy")
    polls <<- polls + 1L
    polls == 2L
  }
  cancelled <- session$ask("x", cancelled = cancel)
  stopifnot(!cancelled$committed, cancelled$finish_reason == "cancelled",
            is.null(cancelled$text), identical(session$history(), one))
  reject(session$ask("x", cancelled = function() stop("interrupted")), "interrupted")
  stopifnot(identical(session$history(), one), session$ask("x")$committed)
  two <- session$history()
  polls <- 0L
  late_close <- function() {
    polls <<- polls + 1L
    if (polls == 2L) session$close()
    FALSE
  }
  stopifnot(!session$ask("x", cancelled = late_close)$committed)
  reject(session$ask("x"), "closed")
  stopifnot(identical(session$history(), two))

  replace_worker <- function() {
    cat("\n# rebuilt\n", file = worker, append = TRUE)
    FALSE
  }
  reject(again$ask("x", cancelled = replace_worker), "changed")
  reject(open(one), "history")
  reject(again$ask("x"), "changed")
  writeLines("other", model)
  reject(open(), "registered")
}
check_session()
cat("Qwen chat session checks passed without models.\n")
