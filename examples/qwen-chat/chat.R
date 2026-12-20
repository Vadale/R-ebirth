# Source from the repository root. See README.md for the Linux CPU build.
qwen_chat <- local({
  context <- 4096L
  byte_limit <- 65536L

  checked <- function(expr) {
    tryCatch(expr, error = function(e) {
      stop(errorCondition(conditionMessage(e), class = "qwen_chat_error"))
    })
  }

  text <- function(x) {
    if (!is.character(x) || !is.null(attributes(x)) || length(x) != 1L ||
        is.na(x) || !nzchar(trimws(x)) || Encoding(x) == "bytes" ||
        !validEnc(x) || grepl("<|", x, fixed = TRUE) || nchar(x, "bytes") > byte_limit) {
      stop("Expected nonempty plain text without control markers (up to 64 KiB).")
    }
    enc2utf8(x)
  }

  limit <- function(x) {
    if (!is.numeric(x) || !is.null(attributes(x)) || length(x) != 1L || !is.finite(x) ||
        x < 1 || x > context || x != floor(x)) stop("Invalid max_tokens.")
    as.integer(x)
  }

  digest <- function(path) {
    hash <- system2("sha256sum", stdin = path, stdout = TRUE)
    if (length(hash) != 1L || !is.null(attr(hash, "status")) ||
        !grepl("^[0-9a-f]{64}  -$", hash)) stop("Cannot verify file identity.")
    substr(hash, 1L, 64L)
  }

  transcript <- function(system, turns) {
    if (!is.list(turns) || !is.null(attributes(turns)) || length(turns) > context) {
      stop("Invalid history.")
    }
    pairs <- lapply(turns, function(pair) {
      if (!identical(names(pair), c("user", "assistant", "max_tokens")) ||
          !identical(pair, list(user = text(pair$user), assistant = text(pair$assistant),
                                max_tokens = limit(pair$max_tokens)))) stop("Invalid history pair.")
      c(pair$user, pair$assistant)
    })
    c(system, unlist(pairs, use.names = FALSE))
  }

  check_size <- function(messages) {
    if (sum(nchar(messages, "bytes") + 1) > byte_limit) stop("Transcript text exceeds 64 KiB.")
  }

  # One private directory and one synchronous child per turn. NUL separates
  # complete UTF-8 fields, including multiline content. No prompt in argv.
  run <- function(worker, model, messages, reserve) {
    dir <- tempfile("qwen-")
    if (!dir.create(dir, mode = "0700")) stop("Cannot prepare worker files.")
    on.exit(unlink(dir, recursive = TRUE))
    input <- file.path(dir, "input")
    output <- file.path(dir, "output")
    writeBin(messages, input, useBytes = TRUE)
    if (file.size(input) != sum(nchar(messages, "bytes") + 1)) stop("Incomplete transcript.")
    status <- system2(worker, shQuote(c(model, reserve)), stdin = input,
                      stdout = output, stderr = file.path(dir, "errors"))
    if (status != 0L) stop("Qwen worker failed.")
    bytes <- readBin(output, "raw", n = byte_limit + 1L)
    ends <- which(bytes == as.raw(0))
    if (length(bytes) > byte_limit || length(ends) != 3L || ends[3] != length(bytes)) {
      stop("Incomplete worker response.")
    }
    fields <- readBin(bytes, "character", n = 3L)
    Encoding(fields) <- "UTF-8"
    reason <- fields[1]
    if (!all(validUTF8(fields)) || !grepl("^[1-9][0-9]{0,5}$", fields[2])) {
      stop("Invalid worker response.")
    }
    count <- as.integer(fields[2])
    if (reason == "overflow" && count > context - reserve) {
      excess <- count + reserve - context
      stop(sprintf("Context overflow by %d %s (%d prompt + %d reserved, capacity %d).",
                   excess, if (excess == 1L) "token" else "tokens", count, reserve, context))
    }
    if (!reason %in% c("stop", "length", "context_full") || count > context - reserve) {
      stop("Inconsistent worker response.")
    }
    list(text = fields[3], finish_reason = reason, prompt_tokens = count,
         committed = reason == "stop")
  }

  function(model, system, history = NULL,
           worker = file.path(Sys.getenv("CARGO_TARGET_DIR", "target/chat-history"), "qwen-turn")) {
    checked({
      model <- normalizePath(model, mustWork = TRUE)
      worker <- normalizePath(worker, mustWork = TRUE)
      if (!isTRUE(file_test("-f", model)) || !isTRUE(file_test("-f", worker)) ||
          file.access(worker, 1L) != 0L) stop("Expected a model file and executable worker.")
      identify <- function() list(gguf = digest(model), worker = digest(worker))
      identity <- identify()
      registry <- read.csv("rebirth/inst/models.csv", stringsAsFactors = FALSE)
      allowed <- c("qwen2.5-0.5b-instruct-q8_0", "qwen2.5-1.5b-instruct-q4_k_m")
      alias <- registry$alias[registry$sha256 == identity$gguf & registry$alias %in% allowed]
      if (length(alias) != 1L || is.na(alias)) stop("Expected a registered Qwen2.5 Instruct GGUF.")
      record <- list(version = 1L, model = alias, identity = identity, system = text(system),
                     settings = list(template = "ChatML", backend = "cpu", context = context,
                                     sampling = "greedy"), turns = list())
      if (!is.null(history)) {
        if (!is.list(history) || !is.list(history$turns)) stop("Invalid history.")
        record$turns <- history$turns
        if (!identical(record, history)) stop("Incompatible history or settings.")
      }
      check_size(transcript(record$system, record$turns))

      busy <- closed <- FALSE
      ask <- function(prompt, max_tokens = 256L, cancelled = function() FALSE) {
        if (closed || busy) stop(errorCondition(if (closed) "Session closed." else "Session busy.",
                                              class = "qwen_chat_error"))
        busy <<- TRUE
        on.exit(busy <<- FALSE)
        checked({
          user <- text(prompt)
          reserve <- limit(max_tokens)
          messages <- c(transcript(record$system, record$turns), user)
          check_size(messages)
          check_files <- function() {
            if (!identical(identity, identify())) stop("Model or worker changed.")
          }
          cancelled_result <- list(text = NULL, finish_reason = "cancelled",
                                   prompt_tokens = NA_integer_, committed = FALSE)
          if (cancelled() || closed) return(cancelled_result)
          check_files()
          result <- run(worker, model, messages, reserve)
          if (cancelled() || closed) return(cancelled_result)
          check_files()
          if (result$committed) {
            pair <- list(user = user, assistant = text(result$text), max_tokens = reserve)
            check_size(c(messages, pair$assistant))
            record$turns[[length(record$turns) + 1L]] <<- pair
          }
          result
        })
      }
      close <- function() {
        closed <<- TRUE
        invisible(NULL)
      }
      list(ask = ask, history = function() record, close = close)
    })
  }
})
