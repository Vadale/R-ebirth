# Ubuntu R release after setup-r-dependencies. No model or installed relm needed.
setwd("examples/topic-labelling")
source("study.R")
root <- tempfile("topic benchmark ")
stopifnot(dir.create(root))
invoke <- function(script, args, error = NULL) {
  log <- tempfile(tmpdir = root)
  status <- system2(file.path(R.home("bin"), "Rscript"), c("--vanilla", script, shQuote(args)),
                    stdout = log, stderr = log)
  lines <- readLines(log)
  if (is.null(error)) {
    if (status != 0L) stop(paste(lines, collapse = "\n"))
  } else {
    stopifnot(status != 0L, any(grepl(error, lines, fixed = TRUE)))
  }
  invisible(lines)
}

demo <- invoke("preflight.R", "cases.csv")
stopifnot("Generation calls: 11 (8 primary + 3 controls)" %in% demo,
          "Held-out groups: 0" %in% demo, "Switch reachable: no" %in% demo)
csv <- file.path(root, "cases.csv")
input <- read.csv("cases.csv")
input$group_id[4] <- input$group_id[1]
write.csv(input, csv, row.names = FALSE)
invoke("preflight.R", csv, "same split")
# The same rejection occurs in run.R before loading relm or looking for weights.
invoke("run.R", c(csv, "missing-a", "missing-b", root), "same split")
input <- read.csv("cases.csv")
input$text_b[3] <- input$text_a[1]
write.csv(input, csv, row.names = FALSE)
invoke("preflight.R", csv, "Repeated text")
input <- read.csv("cases.csv")
input$doc_a[3] <- input$doc_a[1]
write.csv(input, csv, row.names = FALSE)
invoke("preflight.R", csv, "one text and one group")
write.csv(input[rep(1, 65), ], csv, row.names = FALSE)
invoke("preflight.R", csv, "1 to 64 cases")

# Make a trusted synthetic run with one extra case in the first group.
trial <- function(n, expected, feasible, failed = FALSE) {
  run <- tempfile(tmpdir = root)
  stopifnot(dir.create(run))
  i <- seq_len(n + 1L)
  cases <- data.frame(case_id = paste0("case", i), group_id = paste0("private_group_", c(1:n, 1)),
                      split = "heldout", doc_a = paste0("A", i), text_a = paste("private text", i),
                      doc_b = paste0("B", i), text_b = paste("more text", i))
  path <- file.path(run, "cases.csv")
  write.csv(cases, path, row.names = FALSE)
  check <- invoke("preflight.R", path)
  stopifnot(paste("Held-out groups:", n) %in% check, paste("Switch reachable:", feasible) %in% check,
            sprintf("Generation calls: %d (%d primary + 0 controls)", 2 * length(i), 2 * length(i)) %in% check)
  protocol <- list(prompts = setNames(rep("secret prompt", length(i)), cases$case_id),
    models = data.frame(alias = c("original", "alternative"), sha256 = strrep(c("a", "b"), 64)),
    cases_sha256 = unname(file_hashes(path)), source_sha256 = file_hashes(c("study.R", "review.R")),
    challenger_left = rep(TRUE, length(i)), backend = "cpu", context_length = 512L,
    R = R.version.string, relm = "fixture", jsonlite = "fixture", native_sha256 = strrep("d", 64),
    template = "fixture", generation = list(temperature = 0, top_p = 1, seed = 42L, max_tokens = 96L))
  saveRDS(protocol, file.path(run, "protocol.rds"))
  for (role in c("current", "challenger")) {
    saveRDS(list(quantization = "test"), file.path(run, paste0(role, "-model.rds")))
    answers <- lapply(i, function(k) {
      list(status = "cited", seconds = k, text = "secret output",
           label = list(label = role, evidence_ref = cases$doc_a[k]))
    })
    if (failed && role == "challenger") {
      answers[[1]] <- list(status = "error", seconds = 51, reason = "private reason")
      answers[[2]] <- list(status = "invalid_evidence", seconds = 4)
      answers[[3]] <- list(status = "review", seconds = 3)
    }
    saveRDS(setNames(answers, cases$case_id), file.path(run, paste0(role, "-attempts.rds")))
  }
  writeLines(c("complete", study_digest(run, FALSE)), file.path(run, "STATUS"))
  blank <- tempfile(tmpdir = root)
  invoke("review.R", c(run, blank))
  sheet <- read.csv(file.path(blank, "blind-review.csv"), colClasses = "character", na.strings = character())
  sheet$choice <- "left"
  if (failed) sheet$choice[1:3] <- c("right", "tie", "insufficient")
  rated <- file.path(root, "rated.csv")
  write.csv(sheet, rated, row.names = FALSE)
  output <- tempfile(tmpdir = root)
  lines <- invoke("report.R", c(run, output, rated))
  stopifnot(paste("Decision:", expected) %in% lines)
  dir <- file.path(output, "summary")
  s <- readRDS(file.path(dir, "summary.rds"))
  stopifnot(s$decision == expected, s$id == sheet$study_id[1], s$groups == n,
            is.null(s$controls), sum(s$performance$attempts) == 2 * length(i),
            file.exists(file.path(dir, "performance.csv")), file.exists(file.path(dir, "decision.csv")),
            !any(grepl("private|secret", capture.output(dput(s)))))
  if (failed) {
    b <- s$performance[2, ]
    stopifnot(b$errors == 1, b$invalid == 1, b$abstentions == 1, b$attempts == 15,
              s$completed == 14, all(is.na(s$interval)))
  } else if (n == 7) {
    stopifnot(all(is.na(s$interval)))
  } else if (n == 13) {
    stopifnot(round(s$interval[1], 3) == 0.247)
  } else if (n == 14) {
    stopifnot(round(s$interval[1], 3) == 0.274)
  }
  invisible(dir)
}

trial(7L, "insufficient evidence", "no")
trial(8L, "insufficient evidence", "no")
trial(13L, "insufficient evidence", "no")
eligible <- trial(14L, "switch", "yes")
incomplete <- trial(14L, "insufficient evidence", "yes", failed = TRUE)
render <- function(dir) {
  status <- system2("quarto", c("render", shQuote(file.path(dir, "report.qmd"))))
  stopifnot(status == 0L)
  html <- readLines(file.path(dir, "report.html"), warn = FALSE)
  stopifnot(any(grepl("Paired topic benchmark", html, fixed = TRUE)),
            any(grepl("data:image/png", html, fixed = TRUE)),
            !any(grepl("private_group_|private text|secret prompt|secret output|private reason", html)))
}
render(eligible)
render(incomplete)
# The report must reject an aggregate snapshot from a different result.
stopifnot(file.copy(file.path(incomplete, "summary.rds"), eligible, overwrite = TRUE))
log <- file.path(root, "render.log")
status <- system2("quarto", c("render", shQuote(file.path(eligible, "report.qmd"))),
                  stdout = log, stderr = log)
stopifnot(status != 0L, any(grepl("Summary differs", readLines(log), fixed = TRUE)))
cat("Topic preflight and Quarto report checks passed.\n")
