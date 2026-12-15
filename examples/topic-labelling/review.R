# Review trusted local run artifacts. This script never loads a GGUF.
args <- commandArgs(TRUE)
if (!length(args) %in% c(2L, 3L)) stop("Usage: Rscript review.R RUN_DIR NEW_REPORT_DIR [RATINGS.csv]")
run <- args[1]
out <- args[2]
if (!identical(readLines(file.path(run, "STATUS")), "complete")) stop("Incomplete run.")
protocol <- readRDS(file.path(run, "protocol.rds"))
if (!identical(unname(tools::sha256sum("review.R")), unname(protocol$source_sha256["review.R"])))
  stop("Use the scoring rule frozen before inference.")
cases <- read.csv(file.path(run, "cases.csv"), colClasses = "character", na.strings = character())
if (!identical(unname(tools::sha256sum(file.path(run, "cases.csv"))), protocol$cases_sha256))
  stop("Case table differs from the frozen run.")
roles <- c("current", "challenger")
read_arm <- function(role) {
  x <- readRDS(file.path(run, paste0(role, "-attempts.rds")))
  stopifnot(identical(names(x), cases$case_id), !any(vapply(x, is.null, TRUE)))
  data.frame(case_id = names(x), status = vapply(x, "[[", "", "status"),
    seconds = vapply(x, "[[", 0, "seconds"), answer = vapply(x, function(a) {
      if (a$status == "error") return("[generation failed]")
      a$text
    }, ""))
}
a <- read_arm(roles[1])
b <- read_arm(roles[2])
set.seed(2718L)
flip <- sample(c(FALSE, TRUE), nrow(cases), replace = TRUE)
sheet <- data.frame(cases, left = ifelse(flip, b$answer, a$answer),
                    right = ifelse(flip, a$answer, b$answer), choice = "")
choices <- sheet$choice
if (length(args) == 3L) {
  rated <- read.csv(args[3], colClasses = "character", na.strings = character())
  if (anyDuplicated(rated$case_id) || !setequal(rated$case_id, sheet$case_id))
    stop("Each case must appear exactly once in the rating sheet.")
  rated <- rated[match(sheet$case_id, rated$case_id), , drop = FALSE]
  rownames(rated) <- NULL
  stopifnot(identical(names(rated), names(sheet)),
            nrow(rated) == nrow(sheet), identical(rated[names(sheet) != "choice"], sheet[names(sheet) != "choice"]))
  choices <- rated$choice
}
stopifnot(all(choices %in% c("", "left", "right", "tie", "insufficient")))
delta <- ifelse(choices == "tie", 0, ifelse(choices == "left", ifelse(flip, 1, -1),
                                  ifelse(choices == "right", ifelse(flip, -1, 1), NA_real_)))
held <- cases$split == "heldout"
decision <- "insufficient evidence"
interval <- c(NA_real_, NA_real_)
group_count <- length(unique(cases$group_id[held]))
if (group_count >= 8L && !anyNA(delta[held])) {
  # Independent groups get equal weight. Each group's mean preference is in [-1, 1].
  group_means <- tapply(delta[held], cases$group_id[held], mean)
  margin <- sqrt(2 * log(2 / 0.05) / length(group_means))
  interval <- pmax(-1, pmin(1, mean(group_means) + c(-margin, margin)))
  eligible <- function(x) mean(x$status[held] %in% c("cited", "review")) >= 0.90 &&
    median(x$seconds[held]) <= 30
  if (eligible(b) && interval[1] > 0.25) decision <- "switch"
  if (eligible(a) && (!eligible(b) || interval[2] <= 0.25)) decision <- "retain"
}
if (!dir.create(out, showWarnings = FALSE)) stop("Use a new report directory.")
write.csv(sheet, file.path(out, "blind-review.csv"), row.names = FALSE)
attempts <- rbind(data.frame(role = roles[1], a, split = cases$split),
                  data.frame(role = roles[2], b, split = cases$split))
write.csv(attempts, file.path(out, "attempts.csv"), row.names = FALSE)
tally <- as.data.frame.matrix(table(attempts$role, factor(attempts$status,
  levels = c("cited", "review", "invalid_evidence", "error"))))
report <- c("# Paired topic labels", "", paste("Decision:", decision),
  paste("Held-out groups:", group_count),
  paste("Completed held-out ratings:", sum(held & !is.na(delta)), "of", sum(held)),
  if (anyNA(interval)) "Group-level interval unavailable." else
    paste("95% group-level interval:", paste(round(interval, 3), collapse = " to ")),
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
              paste("- Fresh greedy repeat:", same(controls$runs$repeat_run)),
              paste("- Zero coefficient:", same(controls$runs$coefficient_0)),
              paste("- Unit coefficient:", same(controls$runs$coefficient_1)))
}
writeLines(report, file.path(out, "report.md"))
cat(report, sep = "\n")
