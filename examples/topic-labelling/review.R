# Review trusted local run artifacts. This script never loads a GGUF.
source("study.R")
args <- commandArgs(TRUE)
if (!length(args) %in% c(2L, 3L)) stop("Usage: Rscript review.R RUN_DIR NEW_REPORT_DIR [RATINGS.csv]")
run <- args[1]
out <- args[2]
study <- read_study(run)
protocol <- study$protocol
scoring_files <- c("study.R", "review.R", "preflight.R")
if (!identical(file_hashes(scoring_files), protocol$source_sha256[scoring_files]))
  stop("Use the scoring rule frozen before inference. Open the original recipe revision for this study.")
source("preflight.R")
cases <- study$cases
settings <- protocol$settings
if (is.null(settings) || is.null(protocol$plan_id)) stop("Missing frozen benchmark settings or plan ID.")
stopifnot(identical(names(settings), names(benchmark_defaults())),
          identical(protocol$models$alias, c(settings$current, settings$challenger)),
          identical(protocol$generation, generation_settings(settings)),
          length(protocol$plan_id) == 1L, grepl("^[0-9a-f]{64}$", protocol$plan_id))
plan <- study_plan(cases, settings)
rule <- paste0("A switch requires a 95% lower bound strictly above ", settings$min_gain,
               " and an eligible challenger. Eligibility requires at least ", 100 * settings$min_valid,
               "% admissible answers and a median call time of at most ", settings$max_median_seconds,
               " seconds.")
statuses <- c("cited", "review", "invalid_evidence", "error")

# Present both arms in the same format. Keep the original JSON in the analyst's table.
display_answer <- function(attempt) {
  switch(attempt$status,
    cited = sprintf("Label: %s | Source: %s", encodeString(attempt$label$label, quote = '"'),
                    attempt$label$evidence_ref),
    review = "[abstention]",
    invalid_evidence = "[invalid label or citation]",
    error = "[unavailable answer]",
    stop("Unknown attempt status."))
}

read_arm <- function(role) {
  x <- readRDS(file.path(run, paste0(role, "-attempts.rds")))
  stopifnot(identical(names(x), cases$case_id), !any(vapply(x, is.null, TRUE)))
  data.frame(role = role, case_id = cases$case_id, split = cases$split,
             status = vapply(x, "[[", "", "status"), seconds = vapply(x, "[[", 0, "seconds"),
             reason = vapply(x, function(a) {
               if (!is.null(a$reason)) return(a$reason)
               if (!is.null(a$class)) return(a$class)
               ""
             }, ""),
             display = vapply(x, display_answer, ""),
             answer = vapply(x, function(a) if (is.null(a$text)) NA_character_ else a$text, ""),
             row.names = NULL)
}
current <- read_arm("current")
challenger <- read_arm("challenger")
flip <- protocol$challenger_left
stopifnot(is.logical(flip), length(flip) == nrow(cases), !anyNA(flip))
sheet <- data.frame(study_id = study$id, cases,
                    left = ifelse(flip, challenger$display, current$display),
                    right = ifelse(flip, current$display, challenger$display), choice = "")
if (length(args) == 3L) {
  if (!file.exists(args[3])) stop("Supply a local ratings file.")
  rated <- read.csv(args[3], colClasses = "character", na.strings = character(),
                    check.names = FALSE, row.names = NULL, fill = FALSE)
  if (!identical(names(rated), names(sheet))) stop("Unexpected rating columns.")
  if (anyDuplicated(rated$case_id) || !setequal(rated$case_id, sheet$case_id))
    stop("Each case must appear exactly once in the rating sheet.")
  rated <- rated[match(sheet$case_id, rated$case_id), , drop = FALSE]
  rownames(rated) <- NULL
  rated_cols <- setdiff(names(sheet), "choice")
  if (!identical(rated[rated_cols], sheet[rated_cols])) stop("Rating sheet differs from this study.")
  sheet$choice <- rated$choice
}
choices <- sheet$choice
stopifnot(all(choices %in% c("", "left", "right", "tie", "insufficient")))
if (any(sheet$left == sheet$right & choices %in% c("left", "right")))
  stop("Identical answers require a tie or insufficient evidence.")
delta <- rep(NA_real_, nrow(cases))
delta[choices == "tie"] <- 0
preference <- choices %in% c("left", "right")
winner_is_challenger <- (choices == "left") == flip
delta[preference] <- ifelse(winner_is_challenger[preference], 1, -1)
winner <- ifelse(winner_is_challenger, challenger$status, current$status)
if (any(preference & !winner %in% c("cited", "review")))
  stop("A failed or invalid answer cannot win a pair.")

held <- cases$split == "heldout"
decision <- "insufficient evidence"
interval <- c(NA_real_, NA_real_)
group_count <- length(unique(cases$group_id[held]))
summary_row <- function(arm) {
  x <- arm[held, ]
  valid <- x$status %in% c("cited", "review")
  data.frame(role = arm$role[1], attempts = nrow(x), admissible = sum(valid),
             fraction = if (nrow(x)) mean(valid) else NA_real_, median_seconds = median(x$seconds))
}
metrics <- rbind(summary_row(current), summary_row(challenger))
if (group_count >= 8L && !anyNA(delta[held])) {
  # Independent groups get equal weight. Each group's mean preference is in [-1, 1].
  group_means <- tapply(delta[held], cases$group_id[held], mean)
  margin <- sqrt(2 * log(2 / 0.05) / length(group_means))
  interval <- pmax(-1, pmin(1, mean(group_means) + c(-margin, margin)))
  eligible <- setNames(metrics$fraction >= settings$min_valid &
                       metrics$median_seconds <= settings$max_median_seconds, metrics$role)
  if (eligible["challenger"] && interval[1] > settings$min_gain) decision <- "switch"
  if (eligible["current"] && (!eligible["challenger"] || interval[2] <= settings$min_gain)) decision <- "retain"
}
if (!dir.create(out, showWarnings = FALSE)) stop("Use a new report directory.")
write.csv(sheet, file.path(out, "blind-review.csv"), row.names = FALSE)
attempts <- rbind(current, challenger)
write.csv(attempts, file.path(out, "attempts.csv"), row.names = FALSE)
if (length(args) == 3L) {
  paired <- data.frame(sheet[c("study_id", "case_id", "group_id", "split", "choice")],
                       challenger_left = flip, challenger_score = delta)
  write.csv(paired, file.path(out, "paired-scores.csv"), row.names = FALSE)
}
tally <- as.data.frame.matrix(table(attempts$role, factor(attempts$status, levels = statuses)))
report <- c("# Paired topic labels", "", paste("Decision:", decision),
  paste("Study:", study$id),
  paste("Plan:", protocol$plan_id), paste("Call budget:", settings$max_calls), rule,
  paste("Current and challenger:", paste(protocol$models$alias, collapse = " vs ")),
  paste("Held-out groups:", group_count),
  paste("Completed held-out ratings:", sum(held & !is.na(delta)), "of", sum(held)),
  if (anyNA(interval)) "Group-level interval unavailable." else
    paste("95% group-level interval:", paste(round(interval, 3), collapse = " to ")),
  "", "## Held-out validity and cost", "", "```", capture.output(print(metrics, row.names = FALSE)), "```",
  "", "## All attempts, including failures", "", "```", capture.output(print(tally)), "```")
control_path <- file.path(run, "development-controls.rds")
if (file.exists(control_path)) {
  controls <- readRDS(control_path)
  base <- controls$base
  same <- function(x) {
    if (is.null(base$text) || is.null(x$text)) return("unavailable")
    if (identical(base$text, x$text)) "equal" else "different"
  }
  report <- c(report, "", paste("Development control on", controls$case_id),
              paste("- Fresh repeat:", same(controls$runs$repeat_run)),
              paste("- Zero coefficient:", same(controls$runs$coefficient_0)),
              paste("- Unit coefficient:", same(controls$runs$coefficient_1)))
}
writeLines(report, file.path(out, "report.md"))
cat(report, sep = "\n")
