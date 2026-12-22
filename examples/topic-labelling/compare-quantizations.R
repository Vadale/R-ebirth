# From this directory, pass the official 0.5B Q8_0 and Q4_K_M files in that order.
source("study.R")

check_quantizations <- function(paths) {
  # Qwen/Qwen2.5-0.5B-Instruct-GGUF, revision 9217f5db79a29953eb74d5343926648285ec7e67.
  expected <- c(Q8_0 = "ca59ca7f13d0e15a8cfa77bd17e65d24f6844b554a7b6c12e07a5f89ff76844e",
                Q4_K_M = "74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db")
  if (!identical(unname(file_hashes(paths)), unname(expected)))
    stop("Expected the pinned Qwen2.5-0.5B-Instruct GGUF pair in Q8_0, Q4_K_M order.")
  expected
}

quantization_summary <- function(paired) {
  # TV is the sum of positive probability changes in either direction.
  # On a token outside an observed head, its eighth probability is an upper
  # bound. Subtracting that ceiling counts only mass that *must* have moved.
  excess <- function(p, q) {
    keep <- !is.na(p)
    ceiling <- min(q, na.rm = TRUE)
    sum(pmax(0, p[keep] - ifelse(is.na(q[keep]), ceiling, q[keep])))
  }
  rows <- lapply(paired$summary$case_id, function(id) {
    x <- paired$tokens[paired$tokens$case_id == id, ]
    p <- x$prob_current
    q <- x$prob_challenger
    a <- which(x$rank_current == 1L)
    b <- which(x$rank_challenger == 1L)
    # TV = 1 - total overlap. Only shared IDs have a known overlap.
    data.frame(q8_id = x$token_id[a], q8_token = x$token_current[a], q8_prob = p[a],
               q4_id = x$token_id[b], q4_token = x$token_challenger[b], q4_prob = q[b],
               tv_lower = max(excess(p, q), excess(q, p)),
               tv_upper = 1 - sum(pmin(p, q), na.rm = TRUE))
  })
  cbind(paired$summary, do.call(rbind, rows))
}

# llm_logits() returns rows in rank order. Vocabulary IDs, including the
# byte-zero piece, are the common coordinates of the two pinned tokenizers.
probabilities_by_id <- function(x, n, expected) {
  order_by_id <- order(x$token_id)
  if (!identical(x$token_id[order_by_id], seq_len(n)) ||
      !identical(x$rank, seq_len(n)) || !identical(x$prompt_id, rep.int(1L, n)))
    stop("Expected one complete ranked vocabulary.")
  p <- x$prob
  if (any(!is.finite(p)) || any(p < 0 | p > 1) || any(diff(p) > 0) || abs(sum(p) - 1) > 1e-10)
    stop("Invalid full-vocabulary probabilities.")
  for (field in c("token_id", "token", "logit", "prob")) {
    if (!identical(x[[field]][1:8], expected[[field]]))
      stop("Full distribution disagrees with the top eight.")
  }
  p[order_by_id]
}

full_tv <- function(report, current, challenger) {
  if (!identical(names(current), report$case_id) || !identical(names(challenger), report$case_id))
    stop("Full distributions do not match the paired cases.")
  tv <- vapply(report$case_id, function(id) {
    p <- current[[id]]
    q <- challenger[[id]]
    if (length(p) != length(q)) stop("Vocabulary sizes differ.")
    sum(abs(p - q)) / 2
  }, numeric(1), USE.NAMES = FALSE)
  if (any(tv < report$tv_lower - 1e-10 | tv > report$tv_upper + 1e-10))
    stop("Full TV falls outside the top-eight bounds.")
  tv
}

observe_quantization <- function(path, quantization, inputs, full = FALSE) {
  m <- llm(path, backend = "cpu", context_length = 512L, threads = 1L)
  on.exit(close(m))
  info <- unclass(summary(m))
  stopifnot(identical(normalizePath(path), normalizePath(info$path)),
            info$architecture == "qwen2", info$parameters == 630167424,
            info$layers == 24L, info$hidden_size == 896L, info$vocab_size == 151936L,
            info$quantization == quantization, info$backend == "cpu", info$context_length == 512L)
  ids <- lapply(inputs, function(text) {
    tokens <- llm_tokens(m, text)
    if (!identical(llm_tokens(m, tokens, decode = TRUE), text)) stop("Raw input did not round-trip.")
    tokens
  })
  head <- llm_logits(m, unname(inputs), top = 8L)
  repeated <- llm_logits(m, unname(inputs), top = 8L)
  if (!identical(head, repeated)) stop("Unstable repeated top eight for ", quantization)
  info$path <- NULL
  result <- list(info = info, ids = ids, head = head, repeated = repeated)
  if (full) {
    # Materialize one vocabulary at a time. Save only its ID-ordered probabilities.
    probabilities <- lapply(seq_along(inputs), function(i) {
      expected <- head[head$prompt_id == i, ]
      read_probs <- function() {
        x <- llm_logits(m, inputs[[i]], top = info$vocab_size)
        probabilities_by_id(x, info$vocab_size, expected)
      }
      p <- read_probs()
      if (!identical(p, read_probs())) stop("Unstable full distribution for ", quantization)
      p
    })
    result$probabilities <- setNames(probabilities, names(inputs))
  }
  result
}

run_quantizations <- function(args) {
  full <- length(args) == 4L && identical(args[4], "--full")
  if ((length(args) != 3L && !full) || identical(args[3], "--full"))
    stop("Usage: Rscript compare-quantizations.R Q8.gguf Q4.gguf NEW_DIR [--full]")
  out <- args[3]
  if (file.exists(out)) stop("Use a new report directory.")
  hashes <- check_quantizations(args[1:2])
  files <- c("compare-quantizations.R", "diagnostics.R", "diagnostic-plots.R", "study.R")
  sources <- file_hashes(files)
  native <- getLoadedDLLs()[["relm"]][["path"]]
  build <- unname(file_hashes(native))
  inputs <- c(rail = "The train is delayed at the railway",
              books = "Readers can borrow books from the",
              rain = "Forecast: wind, rain and",
              power = "Solar panels on the roof produce",
              music = "Piano, violin and cello are",
              market = "At the farmers' market we bought fresh")
  q8 <- observe_quantization(args[1], "Q8_0", inputs, full)
  q4 <- observe_quantization(args[2], "Q4_K_M", inputs, full)
  paired <- compare_heads(q8$ids, q4$ids, q8$head, q4$head)
  report <- quantization_summary(paired)
  if (full) report$tv_exact <- full_tv(report, q8$probabilities, q4$probabilities)
  stopifnot(identical(hashes, check_quantizations(args[1:2])),
            identical(build, unname(file_hashes(native))), identical(sources, file_hashes(files)))

  if (!dir.create(out, showWarnings = FALSE)) stop("Use a new report directory.")
  write.csv(report, file.path(out, "comparison.csv"), row.names = FALSE)
  write.csv(paired$tokens, file.path(out, "tokens.csv"), row.names = FALSE)
  plot_tokens(file.path(out, "next-token.pdf"), paired$tokens)
  outputs <- c("comparison.csv", "tokens.csv", "next-token.pdf")
  saveRDS(list(inputs = inputs, Q8_0 = q8, Q4_K_M = q4, threads_requested = 1L,
               model_sha256 = hashes, native_sha256 = build, source_sha256 = sources,
               R = R.version.string, relm = as.character(packageVersion("relm")),
               output_sha256 = setNames(file_hashes(file.path(out, outputs)), outputs)),
          file.path(out, "alignment.rds"))
  writeLines(c("complete", file_hashes(file.path(out, "alignment.rds"))), file.path(out, "STATUS"))
  columns <- c("case_id", "q8_token", "q4_token", "shared", "tv_lower", "tv_upper")
  print(report[c(columns, if (full) "tv_exact")], row.names = FALSE)
}

if (sys.nframe() == 0L) {
  library(relm)
  source("diagnostics.R")
  source("diagnostic-plots.R")
  run_quantizations(commandArgs(TRUE))
}
