# Read only data files supplied by the analyst. No packages or model files needed.
benchmark_defaults <- function() {
  list(current = "qwen2.5-0.5b-instruct-q8_0", challenger = "qwen2.5-1.5b-instruct-q4_k_m",
       temperature = 0, top_p = 1, seed = 3107L, max_tokens = 96L,
       min_gain = 0.25, min_valid = 0.90, max_median_seconds = 30, max_calls = 131L)
}

read_settings <- function(path) {
  if (!file.exists(path) || dir.exists(path)) stop("Supply a local settings CSV.")
  row <- read.csv(path, colClasses = "character", na.strings = character(),
                  check.names = FALSE, row.names = NULL, fill = FALSE)
  defaults <- benchmark_defaults()
  if (!identical(names(row), names(defaults))) stop("Expected the benchmark.csv columns in order.")
  if (nrow(row) != 1L) stop("Supply exactly one row of settings.")
  x <- as.list(row)
  if (!setequal(c(x$current, x$challenger), c(defaults$current, defaults$challenger)))
    stop("Use the two different supported aliases as current and challenger.")
  number <- function(key, low, high, whole = FALSE, open_low = FALSE) {
    value <- suppressWarnings(as.numeric(x[[key]]))
    if (!grepl("^[0-9]+([.][0-9]+)?$", x[[key]]) || !is.finite(value) ||
        value < low || value > high || (open_low && value == low) ||
        (whole && !grepl("^[0-9]+$", x[[key]])))
      stop("Invalid benchmark setting: ", key)
    if (whole) as.integer(value) else value
  }
  x$temperature <- number("temperature", 0, 2)
  x$top_p <- number("top_p", 0, 1, open_low = TRUE)
  x$seed <- number("seed", 0, .Machine$integer.max, whole = TRUE)
  x$max_tokens <- number("max_tokens", 1, 511, whole = TRUE)
  x$min_gain <- number("min_gain", 0, 1)
  if (x$min_gain >= 1) stop("min_gain must be below 1.")
  x$min_valid <- number("min_valid", 0, 1, open_low = TRUE)
  x$max_median_seconds <- number("max_median_seconds", 0, Inf, open_low = TRUE)
  x$max_calls <- number("max_calls", 1, 131, whole = TRUE)
  x
}

read_cases <- function(path) {
  if (!file.exists(path) || dir.exists(path)) stop("Supply a local CSV file.")
  input_hash <- unname(file_hashes(path))
  cases <- read.csv(path, colClasses = "character", na.strings = character(),
                    check.names = FALSE, row.names = NULL, fill = FALSE)
  fields <- c("case_id", "group_id", "split", "doc_a", "text_a", "doc_b", "text_b")
  if (!identical(input_hash, unname(file_hashes(path)))) stop("Case file changed while reading.")
  if (!identical(names(cases), fields)) stop("Expected columns in order: ", paste(fields, collapse = ", "))
  if (nrow(cases) < 1L || nrow(cases) > 64L) stop("Supply 1 to 64 cases.")
  if (anyNA(cases) || any(!nzchar(trimws(as.matrix(cases))))) stop("Fill in every case field.")
  if (any(trimws(cases$group_id) != cases$group_id)) stop("Remove surrounding spaces from group IDs.")
  if (anyDuplicated(cases$case_id)) stop("Use a unique ID for each case.")
  if (!all(cases$split %in% c("development", "validation", "heldout")))
    stop("Use development, validation or heldout for each split.")
  if (any(nchar(c(cases$text_a, cases$text_b), type = "bytes") > 1024L))
    stop("Each document must fit in 1024 bytes.")
  ids <- c(cases$case_id, cases$doc_a, cases$doc_b)
  if (!all(grepl("^[A-Za-z0-9_-]{1,24}$", ids, useBytes = TRUE)))
    stop("Use 1 to 24 ASCII letters, digits, underscores or hyphens for case and document IDs.")
  if (any(cases$doc_a == cases$doc_b)) stop("Use two distinct document IDs in each pair.")
  if (anyDuplicated(unique(cases[c("group_id", "split")])$group_id))
    stop("Assign every case in a group to the same split.")
  docs <- rbind(data.frame(id = cases$doc_a, text = cases$text_a, group = cases$group_id),
                data.frame(id = cases$doc_b, text = cases$text_b, group = cases$group_id))
  if (anyDuplicated(unique(docs)$id)) stop("A document ID must identify one text and one group.")
  if (anyDuplicated(unique(docs[c("text", "group")])$text)) stop("Repeated text must stay in one group.")
  list(cases = cases, hash = input_hash)
}

study_plan <- function(cases, settings = benchmark_defaults()) {
  splits <- c("development", "validation", "heldout")
  count <- function(x) tabulate(match(x$split, splits), nbins = length(splits))
  coverage <- data.frame(split = splits, cases = count(cases),
                         groups = count(unique(cases[c("group_id", "split")])))
  n <- coverage$groups[3]
  # Best case for the frozen review.R rule. Test both sides against the scorer.
  counts <- 8:64
  bounds <- 1 - sqrt(2 * log(2 / 0.05) / counts)
  best <- bounds[match(n, counts)]
  first <- counts[which(bounds > settings$min_gain)[1L]]
  primary <- 2L * nrow(cases)
  controls <- if (coverage$cases[1] > 0) 3L else 0L
  if (primary + controls > settings$max_calls)
    stop("This plan needs ", primary + controls, " generation calls, exceeding max_calls.")
  list(coverage = coverage, groups = n, primary = primary, controls = controls,
       best = best, first = first, reachable = !is.na(best) && best > settings$min_gain, settings = settings)
}

show_plan <- function(plan) {
  cfg <- plan$settings
  cat("Current:", cfg$current, "\nChallenger:", cfg$challenger, "\n")
  cat("Temperature:", cfg$temperature, " Top-p:", cfg$top_p, " Seed:", cfg$seed,
      " Answer tokens:", cfg$max_tokens, "\n")
  cat("Minimum gain:", cfg$min_gain, " Minimum admissible fraction:", cfg$min_valid,
      " Maximum median seconds:", cfg$max_median_seconds, " Call budget:", cfg$max_calls, "\n")
  print(plan$coverage, row.names = FALSE)
  cat(sprintf("Generation calls: %d (%d primary + %d controls)\n",
              plan$primary + plan$controls, plan$primary, plan$controls))
  cat(sprintf("Held-out groups: %d\n", plan$groups))
  cat(sprintf("Switch reachable: %s\n", if (plan$reachable) "yes" else "no"))
  if (!plan$controls) cat("No development cases. Controls and development diagnostics are unavailable.\n")
  if (!plan$coverage$cases[2]) cat("No validation cases for selecting settings.\n")
  if (is.na(plan$best)) {
    cat("Descriptive only. The interval requires at least eight independent held-out groups.\n")
  } else {
    cat(sprintf("Best possible 95%% lower bound: %.3f (must exceed %s).\n", plan$best, cfg$min_gain))
  }
  if (!is.na(plan$first)) {
    cat("A switch first becomes possible at", plan$first, "independent groups under perfect scores.\n")
  } else {
    cat("Even 64 independent groups cannot reach this gain threshold.\n")
  }
  cat("Confirm group independence, complete ratings and resource limits.\n")
}

# A plan binds the two input files to the recipe before the first call.
recipe_hashes <- function() {
  file_hashes(c("run.R", "preflight.R", "study.R", "review.R", "label.schema.json"))
}

generation_settings <- function(cfg) {
  c(list(chat = TRUE), cfg[c("temperature", "top_p", "seed", "max_tokens")])
}

load_plan <- function(path, creating = FALSE) {
  folder <- dir.exists(path)
  if (!folder && basename(path) == "cases.csv" && file.exists(file.path(dirname(path), "STATUS")) &&
      file.exists(file.path(dirname(path), "benchmark.csv")))
    stop("Supply the plan directory to use its frozen settings.")
  cases_path <- if (folder) file.path(path, "cases.csv") else path
  profile <- file.path(path, "benchmark.csv")
  sources <- recipe_hashes()
  hashes <- function() unname(file_hashes(c(cases_path, if (folder) profile)))
  before <- hashes()
  id <- tools::sha256sum(bytes = charToRaw(paste(c("topic-plan-v1", before, sources), collapse = "\n")))
  if (folder && !creating && !identical(readLines(file.path(path, "STATUS")), c("topic-plan-v1", id)))
    stop("The plan changed. Check the original files and recipe.")
  input <- read_cases(cases_path)
  cfg <- if (folder) read_settings(profile) else benchmark_defaults()
  if (!identical(before, hashes()) || !identical(sources, recipe_hashes())) stop("The plan changed while reading.")
  list(id = id, cases = input$cases, hash = input$hash, source_sha256 = sources,
       settings = cfg, plan = study_plan(input$cases, cfg),
       aliases = c(current = cfg$current, challenger = cfg$challenger),
       generation = generation_settings(cfg))
}

if (sys.nframe() == 0L) {
  source("study.R")
  args <- commandArgs(TRUE)
  if (!length(args) %in% c(1L, 3L))
    stop("Usage: Rscript preflight.R PLAN_DIR or CASES.csv [BENCHMARK.csv NEW_PLAN_DIR]")
  if (length(args) == 1L) {
    input <- load_plan(args[1])
    show_plan(input$plan)
    if (dir.exists(args[1])) writeLines(paste("Saved plan SHA-256:", input$id))
  } else {
    original <- unname(file_hashes(args[1:2]))
    checked <- study_plan(read_cases(args[1])$cases, read_settings(args[2]))
    out <- args[3]
    if (!dir.create(out, showWarnings = FALSE)) stop("Use a new plan directory.")
    files <- file.path(out, c("cases.csv", "benchmark.csv"))
    if (!all(file.copy(args[1:2], files)) || !identical(original, unname(file_hashes(files))))
      stop("Could not copy the original plan inputs.")
    input <- load_plan(out, creating = TRUE)
    stopifnot(identical(checked, input$plan))
    writeLines(c("topic-plan-v1", input$id), file.path(out, "STATUS"))
    show_plan(input$plan)
    writeLines(paste("Saved plan SHA-256:", input$id))
  }
}
