# Run directly or source from run.R. Only the case file is needed.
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

study_plan <- function(cases) {
  splits <- c("development", "validation", "heldout")
  count <- function(x) tabulate(match(x$split, splits), nbins = length(splits))
  coverage <- data.frame(split = splits, cases = count(cases),
                         groups = count(unique(cases[c("group_id", "split")])))
  n <- coverage$groups[3]
  # Best case for the frozen review.R rule. Test both sides against the scorer.
  best <- if (n >= 8L) 1 - sqrt(2 * log(2 / 0.05) / n) else NA_real_
  list(coverage = coverage, groups = n, primary = 2L * nrow(cases),
       controls = if (coverage$cases[1] > 0) 3L else 0L,
       best = best, reachable = !is.na(best) && best > 0.25)
}

show_plan <- function(plan) {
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
    cat(sprintf("Best possible 95%% lower bound: %.3f (must exceed 0.25).\n", plan$best))
  }
  cat("A switch first becomes possible at 14 independent groups under perfect scores.\n",
      "This checks feasibility only. Confirm group independence, complete ratings and resource limits.\n",
      sep = "")
}

if (sys.nframe() == 0L) {
  source("study.R")
  args <- commandArgs(TRUE)
  if (length(args) != 1L) stop("Usage: Rscript preflight.R CASES.csv")
  show_plan(study_plan(read_cases(args[1])$cases))
}
