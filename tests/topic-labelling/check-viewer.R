# Ubuntu R release. Synthetic data only, no installed relm or GGUF files.
setwd("examples/topic-labelling")
source("study.R")
source("preflight.R")
root <- tempfile("topic view ")
run <- file.path(root, "study")
stopifnot(dir.create(root), dir.create(run))
i <- 1:15
cases <- data.frame(case_id = sprintf("%03d", i), group_id = paste0("group", i),
                    split = c("development", rep("heldout", 14)),
                    doc_a = paste0("A", i), text_a = paste("First", i),
                    doc_b = paste0("B", i), text_b = paste("Second", i))
cases$text_a[1] <- "</script>\n\t%3C Città"
path <- file.path(run, "cases.csv")
write.csv(cases, path, row.names = FALSE)
input <- load_plan(file.path(run, "cases.csv"))
protocol <- list(settings = input$settings, plan_id = input$id, generation = input$generation,
                 prompts = setNames(rep("secret_prompt", 15), cases$case_id),
                 models = data.frame(alias = unname(input$aliases), sha256 = strrep(c("a", "b"), 64)),
                 cases_sha256 = unname(file_hashes(path)), source_sha256 = input$source_sha256,
                 challenger_left = i %% 2 == 0, backend = "cpu", context_length = 512L,
                 R = R.version.string, relm = "fixture", native_sha256 = strrep("d", 64),
                 template = "fixture")
saveRDS(protocol, file.path(run, "protocol.rds"))
for (role in c("current", "challenger")) {
  saveRDS(list(quantization = "test", path = "secret_path"), file.path(run, paste0(role, "-model.rds")))
  answers <- lapply(i, function(k) {
    list(status = "cited", seconds = k, text = "secret_raw",
         label = list(label = role, evidence_ref = cases$doc_a[k]))
  })
  answers[[1]] <- if (role == "current") list(status = "review", seconds = 1) else
    list(status = "error", seconds = 2, reason = "secret_error")
  saveRDS(setNames(answers, cases$case_id), file.path(run, paste0(role, "-attempts.rds")))
}
control <- list(status = "error", seconds = 1)
saveRDS(list(case_id = "001", base = control,
             runs = list(repeat_run = control, coefficient_0 = control, coefficient_1 = control)),
        file.path(run, "development-controls.rds"))
id <- study_digest(run, TRUE)
writeLines(c("complete", id), file.path(run, "STATUS"))

build <- function(ratings = NULL, error = NULL) {
  out <- tempfile(tmpdir = root)
  input <- NULL
  if (!is.null(ratings)) {
    input <- file.path(root, "ratings.csv")
    write.csv(ratings, input, row.names = FALSE)
  }
  log <- paste0(out, ".log")
  code <- system2(file.path(R.home("bin"), "Rscript"),
                  c("--vanilla", "view.R", shQuote(c(run, out, input))), stdout = log, stderr = log)
  page <- file.path(out, "topics.html")
  if (!is.null(error)) {
    stopifnot(code != 0L, any(grepl(error, readLines(log), fixed = TRUE)), !file.exists(page))
    return(invisible(NULL))
  }
  if (code != 0L) stop(paste(readLines(log), collapse = "\n"))
  html <- readLines(page, encoding = "UTF-8")
  stopifnot(!any(grepl("secret_|https?://|@@|innerHTML", html)),
            any(grepl("%3C%2Fscript%3E%0A%09%253C", html, fixed = TRUE)),
            !file.exists(file.path(out, "summary", "topics.html")))
  # Check the data embedded for the browser independently of its rendering.
  block <- function(id) {
    from <- match(sprintf('<script type="text/plain" id="%s">', id), html) + 1L
    to <- which(html == "</script>" & seq_along(html) > from)[1L] - 1L
    read.delim(text = html[from:to], colClasses = "character", na.strings = character(), quote = "")
  }
  list(pairs = block("pairs"), result = block("result"), controls = block("controls"),
       layers = if (nzchar(Sys.getenv("RELM_TOPIC_DIAGNOSTICS"))) block("layers"),
       sheet = read.csv(file.path(out, "blind-review.csv"), colClasses = "character", na.strings = character()))
}
Sys.unsetenv(c("RELM_TOPIC_DIAGNOSTICS", "RELM_SIMULATED_RATINGS"))
blank <- build()
stopifnot(all(blank$pairs$choice == ""), all(blank$pairs$score == ""),
          blank$result$ratings == "none", blank$result$ratings_sha256 == "",
          is.null(blank$layers), blank$controls$vs_baseline[2] == "unavailable",
          blank$pairs$current_status[1] == "review", blank$pairs$challenger_status[1] == "error",
          URLdecode(blank$result$decision) == "insufficient evidence")
sheet <- blank$sheet
sheet$choice <- ifelse(i %% 2 == 0, "left", "right")
sheet$choice[1] <- "tie"
wins <- build(sheet[15:1, ])
stopifnot(wins$result$decision == "switch", wins$result$groups == "14",
          wins$result$ratings == "imported",
          wins$result$ratings_sha256 == unname(file_hashes(file.path(root, "ratings.csv"))),
          identical(wins$pairs$case_id, cases$case_id), identical(wins$pairs$choice, sheet$choice),
          identical(wins$pairs$score, c("0", rep("1", 14))))
losses <- build(transform(sheet, choice = ifelse(i == 1, "tie", ifelse(i %% 2 == 0, "right", "left"))))
stopifnot(losses$result$decision == "retain", all(losses$pairs$score[-1] == "-1"))
sheet$choice[2:4] <- c("", "insufficient", "tie")
Sys.setenv(RELM_SIMULATED_RATINGS = "1")
partial <- build(sheet)
stopifnot(identical(partial$pairs$score[2:4], c("", "", "0")),
          partial$result$ratings == "simulated", partial$result$ratings_sha256 != wins$result$ratings_sha256,
          URLdecode(partial$result$decision) == "insufficient evidence", partial$result$lower == "")
build(transform(sheet, study_id = "another"), "differs from this study")
build(transform(sheet, right = "edited"), "differs from this study")

# A separate diagnostic record must match the study, inputs, code and exact table bytes.
diag <- file.path(root, "diagnostics")
stopifnot(dir.create(diag))
files <- c("token-agreement.csv", "layer-dynamics.csv")
write.csv(data.frame(case_id = "001", top1_equal = TRUE, shared = 6L),
          file.path(diag, files[1]), row.names = FALSE)
layers <- data.frame(case_id = "001", role = rep(c("current", "challenger"), each = 5),
                     position = 2L, layer = rep(1:5, 2), rms = 1:10)
write.csv(layers, file.path(diag, files[2]), row.names = FALSE)
tokens <- list("001" = 1:2)
record <- list(study_id = paste0("run_", id), inputs = setNames(cases$text_a[1], "001"),
               current_ids = tokens, challenger_ids = tokens, models = protocol$models,
               native_sha256 = protocol$native_sha256,
               source_sha256 = file_hashes(c("compare-models.R", "study.R", "diagnostics.R", "diagnostic-plots.R")),
               output_sha256 = setNames(file_hashes(file.path(diag, files)), files))
seal <- function(x) {
  manifest <- file.path(diag, "alignment.rds")
  saveRDS(x, manifest)
  writeLines(c("complete", file_hashes(manifest)), file.path(diag, "STATUS"))
}
Sys.setenv(RELM_TOPIC_DIAGNOSTICS = diag)
seal(within(record, study_id <- "other"))
build(error = "do not match this study")
seal(record)
profile <- build()$layers
stopifnot(nrow(profile) == 10L, all(profile$case_id == "001"), identical(profile$rms, as.character(1:10)))
writeLines("changed", file.path(diag, files[2]))
build(error = "tables differ")
writeLines("changed", file.path(diag, "alignment.rds"))
build(error = "changed diagnostic record")
cat("Topic analyst viewer checks passed.\n")
