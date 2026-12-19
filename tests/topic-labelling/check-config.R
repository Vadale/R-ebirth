# Ubuntu R release. Prepare a real plan and exercise the CLI without any GGUF.
setwd("examples/topic-labelling")
source("study.R")
root <- tempfile("topic plan ")
stopifnot(dir.create(root))
invoke <- function(script, args, error = NULL) {
  log <- tempfile(tmpdir = root)
  status <- system2(file.path(R.home("bin"), "Rscript"), c("--vanilla", script, shQuote(args)),
                    stdout = log, stderr = log)
  lines <- readLines(log)
  if (is.null(error)) {
    if (status != 0L) stop(paste(lines, collapse = "\n"))
  } else if (status == 0L || !any(grepl(error, lines, fixed = TRUE))) {
    stop("Expected ", error, " in ", paste(lines, collapse = "\n"))
  }
  invisible(lines)
}

plan <- file.path(root, "first plan")
args <- c("cases.csv", "benchmark.csv", plan)
lines <- invoke("preflight.R", args)
stopifnot("Generation calls: 11 (8 primary + 3 controls)" %in% lines, file.exists(file.path(plan, "STATUS")))
invoke("preflight.R", args, "new plan directory")
source("preflight.R")
demo <- load_plan(plan)
stopifnot(identical(demo$cases, read_cases("cases.csv")$cases),
          identical(demo$settings, benchmark_defaults()))
custom <- read.csv("benchmark.csv")
custom[c("current", "challenger")] <- custom[c("challenger", "current")]
custom$seed <- 12L
custom$max_tokens <- 72L
custom$temperature <- 0.6
custom$top_p <- 0.92
custom$min_gain <- 0.1
custom$min_valid <- 0.85
custom$max_median_seconds <- 5
custom$max_calls <- 11L
profile <- file.path(root, "custom.csv")
prepare <- function(values, error = NULL) {
  write.csv(values, profile, row.names = FALSE)
  target <- tempfile(tmpdir = root)
  invoke("preflight.R", c("cases.csv", profile, target), error)
  if (!is.null(error)) stopifnot(!dir.exists(target))
  invisible(target)
}
for (field in names(custom)) {
  invalid <- custom
  invalid[[field]] <- if (field == "current") custom$challenger else if (field == "challenger") "other" else "-1"
  prepare(invalid, field)
}
prepare(transform(custom, extra = 1), "columns")
prepare(rbind(custom, custom), "one row")
prepare(transform(custom, top_p = 0), "top_p")
prepare(transform(custom, min_valid = 1.01), "min_valid")
prepare(transform(custom, temperature = Inf), "temperature")
prepare(transform(custom, seed = 0.1), "seed")
prepare(transform(custom, seed = "12oops"), "seed")
prepare(transform(custom, max_tokens = 512), "max_tokens")
prepare(transform(custom, min_gain = 1), "min_gain")
prepare(transform(custom, max_median_seconds = 0), "max_median_seconds")
prepare(transform(custom, max_calls = 10L), "11 generation calls")
second <- prepare(custom)
write.csv(transform(custom, min_gain = 0.5), profile, row.names = FALSE)
ready <- load_plan(second)
stopifnot(identical(ready$plan$first, 10L), is.na(load_plan(prepare(transform(custom, min_gain = 0.8)))$plan$first))
stopifnot(paste("Saved plan SHA-256:", ready$id) %in% invoke("preflight.R", second))
stopifnot(identical(ready$aliases, c(current = "qwen2.5-1.5b-instruct-q4_k_m",
                                    challenger = "qwen2.5-0.5b-instruct-q8_0")),
          identical(ready$generation, list(chat = TRUE, temperature = 0.6, top_p = 0.92,
                                           seed = 12L, max_tokens = 72L)),
          ready$settings$min_gain == 0.1, ready$settings$min_valid == 0.85,
          ready$settings$max_median_seconds == 5, ready$settings$max_calls == 11L,
          ready$id != demo$id)
# Pointing into the plan directory must not silently revert to default settings.
invoke("run.R", c(file.path(second, "cases.csv"), "absent-current", "absent-challenger", root),
       "plan directory")
# None of these invocations may reach library(relm), model hashing or generation.
for (file in c("benchmark.csv", "cases.csv", "STATUS")) {
  target <- prepare(custom)
  cat("\nchanged", file = file.path(target, file), append = TRUE)
  invoke("run.R", c(target, "absent-current", "absent-challenger", root), "plan changed")
}
cat("Topic configuration checks passed.\n")
