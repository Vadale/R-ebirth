# Ubuntu R release. Exercise the browser's CSV code against the original scorer.
test <- normalizePath("tests/topic-labelling/check-blind.js")
setwd("examples/topic-labelling")
source("study.R")
source("preflight.R")
root <- tempfile("blind-")
run <- file.path(root, "study")
stopifnot(dir.create(root), dir.create(run))
cases <- data.frame(case_id = c("001", "two", "three", "four", "five"), group_id = paste0("g", 1:5),
                    split = "validation", doc_a = paste0("A", 1:5), text_a = paste("First", 1:5),
                    doc_b = paste0("B", 1:5), text_b = paste("Second", 1:5))
cases$text_a[1] <- "Città, \"München\"\n東京 </script>"
cases$text_b[1] <- "NA"
write.csv(cases, file.path(run, "cases.csv"), row.names = FALSE)
input <- load_plan(file.path(run, "cases.csv"))
protocol <- list(settings = input$settings, plan_id = input$id, generation = input$generation,
                 prompts = setNames(rep("prompt", 5), cases$case_id),
                 models = data.frame(alias = unname(input$aliases)),
                 cases_sha256 = unname(tools::sha256sum(file.path(run, "cases.csv"))),
                 source_sha256 = input$source_sha256,
                 challenger_left = c(TRUE, TRUE, FALSE, FALSE, TRUE))
saveRDS(protocol, file.path(run, "protocol.rds"))
label <- function(i, value) {
  list(status = "cited", label = list(label = value, evidence_ref = cases$doc_a[i]), seconds = 1)
}
failure <- function(status) list(status = status, seconds = 1)
same <- label(3, "Equal")
for (role in c("current", "challenger")) {
  answers <- if (role == "current") {
    list(label(1, "Trains"), failure("review"), same, failure("error"), label(5, "Unrated"))
  } else {
    list(label(1, 'Bus, "tram"'), failure("invalid_evidence"), same, label(4, "Ferries"), label(5, "Boats"))
  }
  saveRDS(role, file.path(run, paste0(role, "-model.rds")))
  saveRDS(setNames(answers, cases$case_id), file.path(run, paste0(role, "-attempts.rds")))
}
writeLines(c("complete", study_digest(run, FALSE)), file.path(run, "STATUS"))
review <- function(name, ratings = NULL) {
  out <- file.path(root, name)
  status <- system2(file.path(R.home("bin"), "Rscript"),
                    c("--vanilla", "review.R", shQuote(c(run, out, ratings))), stdout = FALSE)
  stopifnot(status == 0L)
  file.path(out, "blind-review.csv")
}
original <- review("blank")
rated <- file.path(root, "rated.csv")
stopifnot(system2("node", shQuote(c(test, original, rated))) == 0L)
returned <- review("scored", rated)
read <- function(file) read.csv(file, colClasses = "character", na.strings = character())
expected <- read(original)
expected$choice <- c("left", "right", "tie", "insufficient", "")
stopifnot(identical(read(returned), expected), !("relm" %in% loadedNamespaces()))
cat("Blind topic interface checks passed.\n")
