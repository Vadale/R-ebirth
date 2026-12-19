# Model-free regression checks for the topic example. Run from the repository root.
setwd("examples/topic-labelling")
source("study.R")
source("preflight.R")
root <- tempfile("paired-")
run <- file.path(root, "study")
stopifnot(dir.create(root), dir.create(run))
cases <- data.frame(case_id = paste0("c", 1:40), group_id = paste0("g", 1:40),
                    split = "heldout", doc_a = paste0("A", 1:40), text_a = paste("First record", 1:40),
                    doc_b = paste0("B", 1:40), text_b = paste("Second record", 1:40))
write.csv(cases, file.path(run, "cases.csv"), row.names = FALSE)
flip <- rep(c(TRUE, FALSE), 20)
input <- load_plan(file.path(run, "cases.csv"))
protocol <- list(settings = input$settings, plan_id = input$id, generation = input$generation,
                 prompts = setNames(rep("prompt", 40), cases$case_id),
                 models = data.frame(alias = unname(input$aliases)),
                 cases_sha256 = unname(tools::sha256sum(file.path(run, "cases.csv"))),
                 source_sha256 = input$source_sha256,
                 challenger_left = flip)
saveRDS(protocol, file.path(run, "protocol.rds"))
for (role in c("current", "challenger")) {
  saveRDS(role, file.path(run, paste0(role, "-model.rds")))
  answers <- lapply(cases$doc_a, function(id) {
    list(text = sprintf('{"label":"%s","evidence_ref":"%s"}', role, id), seconds = 1, status = "cited",
         label = list(label = role, evidence_ref = id))
  })
  saveRDS(setNames(answers, cases$case_id), file.path(run, paste0(role, "-attempts.rds")))
}
seal <- function() writeLines(c("complete", study_digest(run, FALSE)), file.path(run, "STATUS"))
seal()

score <- function(sheet = NULL, decision = NULL, error = NULL) {
  target <- tempfile(tmpdir = root)
  input <- NULL
  if (!is.null(sheet)) {
    input <- file.path(root, "rated.csv")
    write.csv(sheet, input, row.names = FALSE)
  }
  log <- paste0(target, ".log")
  result <- system2(file.path(R.home("bin"), "Rscript"),
                    c("--vanilla", "review.R", shQuote(c(run, target, input))), stdout = log, stderr = log)
  if (!is.null(error)) {
    stopifnot(result != 0L, any(grepl(error, readLines(log), fixed = TRUE)), !dir.exists(target))
  } else {
    if (result != 0L) stop(paste(readLines(log), collapse = "\n"))
    stopifnot(paste("Decision:", decision) %in% readLines(file.path(target, "report.md")))
  }
  invisible(target)
}
read_sheet <- function(path) read.csv(file.path(path, "blind-review.csv"), colClasses = "character",
                                     na.strings = character())
sheet <- read_sheet(score(decision = "insufficient evidence"))
sheet$choice <- rep(c("left", "right"), 20)
scored <- score(sheet[40:1, ], "switch")
stopifnot(identical(sheet, read_sheet(scored)),
          all(read.csv(file.path(scored, "paired-scores.csv"))$challenger_score == 1))
score(transform(sheet, choice = rep(c("right", "left"), 20)), "retain")
score(transform(sheet, choice = "insufficient"), "insufficient evidence")
score(transform(sheet, study_id = "other"), error = "differs from this study")
score(sheet[-1, ], error = "exactly once")
score(rbind(sheet, sheet[1, ]), error = "exactly once")
score(transform(sheet, left = "edited"), error = "differs from this study")

arm <- file.path(run, "challenger-attempts.rds")
original <- readRDS(arm)
stopifnot(file.copy(file.path(run, "current-attempts.rds"), arm, overwrite = TRUE))
score(error = "changed after inference")
seal()
identical_pair <- read_sheet(score(decision = "insufficient evidence"))
score(transform(identical_pair, choice = "left"), error = "Identical answers")
score(transform(identical_pair, choice = "tie"), "insufficient evidence")

# A failed generation stays in the denominator even if all other pairs prefer the challenger.
failed <- original
failed[1:5] <- rep(list(list(status = "error", seconds = 2)), 5)
saveRDS(failed, arm)
seal()
partial <- read_sheet(score(decision = "insufficient evidence"))
partial$choice <- sheet$choice
score(partial, error = "cannot win")
partial$choice[1:5] <- "tie"
score(partial, "retain")
slow <- lapply(original, function(answer) {
  answer$seconds <- 31
  answer
})
saveRDS(slow, arm)
seal()
over_budget <- read_sheet(score(decision = "insufficient evidence"))
over_budget$choice <- sheet$choice
score(over_budget, "retain")
saveRDS(original, arm)
cases$group_id <- "one"
write.csv(cases, file.path(run, "cases.csv"), row.names = FALSE)
protocol$cases_sha256 <- unname(tools::sha256sum(file.path(run, "cases.csv")))
protocol$plan_id <- load_plan(file.path(run, "cases.csv"))$id
saveRDS(protocol, file.path(run, "protocol.rds"))
seal()
one_group <- read_sheet(score(decision = "insufficient evidence"))
one_group$choice <- sheet$choice
score(one_group, "insufficient evidence")
cat("Topic review checks passed.\n")
