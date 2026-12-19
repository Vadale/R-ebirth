# Run from examples/topic-labelling with the arguments used by report.R.
# The resulting HTML includes private documents and the unblinded assignment.
source("study.R")
assets <- "../experiment-replay"
source(file.path(assets, "page.R"))

# These are separate forward passes on the first documents of development pairs.
# Only load from a trusted local directory. Checksums guard against mixed files.
read_diagnostics <- function(path, study) {
  manifest <- file.path(path, "alignment.rds")
  status <- readLines(file.path(path, "STATUS"))
  if (!identical(status, c("complete", unname(file_hashes(manifest)))))
    stop("Incomplete or changed diagnostic record.")
  record <- readRDS(manifest)
  protocol <- study$protocol
  dev <- head(which(study$cases$split == "development"), 2L)
  inputs <- setNames(study$cases$text_a[dev], study$cases$case_id[dev])
  sources <- c("compare-models.R", "study.R", "diagnostics.R", "diagnostic-plots.R")
  if (!length(dev) || !identical(record$study_id, study$id) ||
      !identical(record$models, protocol$models) ||
      !identical(record$native_sha256, protocol$native_sha256) ||
      !identical(record$inputs, inputs) || !identical(names(record$current_ids), names(inputs)) ||
      any(lengths(record$current_ids) == 0L) || !identical(record$current_ids, record$challenger_ids) ||
      !identical(record$source_sha256, file_hashes(sources)))
    stop("Diagnostics do not match this study or diagnostic code.")

  files <- c("token-agreement.csv", "layer-dynamics.csv")
  paths <- file.path(path, files)
  check_files <- function() {
    if (!identical(unname(file_hashes(paths)), unname(record$output_sha256[files])))
      stop("Diagnostic tables differ from the recording.")
  }
  check_files()
  # Read identifiers as text even if a case is named 001 or NA.
  agreement <- read.csv(paths[1], colClasses = c(case_id = "character"), na.strings = character())
  layers <- read.csv(paths[2], colClasses = c(case_id = "character"), na.strings = character())
  check_files()
  stopifnot(identical(agreement$case_id, names(inputs)),
            identical(layers$case_id, rep(rep(names(inputs), each = 5L), 2L)),
            identical(layers$role, rep(c("current", "challenger"), each = 5L * length(dev))),
            all(layers$position == lengths(record$current_ids)[layers$case_id]),
            all(is.finite(layers$rms)), all(layers$rms >= 0))
  list(id = status[2], agreement = agreement[c("case_id", "top1_equal", "shared")],
       layers = layers[c("case_id", "role", "position", "layer", "rms")])
}

args <- commandArgs(TRUE)
if (!length(args) %in% 2:3) stop("Usage: Rscript view.R RUN_DIR NEW_ANALYSIS_DIR [RATINGS.csv]")
rating_hash <- if (length(args) == 3L) unname(file_hashes(args[3])) else ""
diagnostic_dir <- Sys.getenv("RELM_TOPIC_DIAGNOSTICS")
extra <- NULL
if (nzchar(diagnostic_dir)) {
  origin <- read_study(args[1])
  extra <- read_diagnostics(diagnostic_dir, origin)
}

# This validates the sheet and runs the frozen scorer. Never reconstruct
# assignments or the switching decision from mutable CSV exports.
source("report.R")
if (!is.null(extra) && !identical(origin$id, study$id)) stop("Study changed during replay.")
if (nzchar(rating_hash) && !identical(rating_hash, unname(file_hashes(args[3]))))
  stop("Rating file changed during replay.")
stopifnot(nrow(cases) %in% 1:64, all(cases$split %in% c("development", "validation", "heldout")))
cfg <- s$settings
rating_type <- if (!nzchar(rating_hash)) "none" else if (Sys.getenv("RELM_SIMULATED_RATINGS") == "1") {
  "simulated"
} else "imported"
result <- data.frame(id = s$id, decision = s$decision, groups = s$groups, scored = s$completed,
                     held = sum(held), estimate = s$estimate, lower = s$interval[1], upper = s$interval[2],
                     rule = s$rule, plan_id = s$plan_id,
                     max_calls = s$limits$max_calls,
                     ratings = rating_type, ratings_sha256 = rating_hash, s$outcomes,
                     relm = cfg$relm, backend = cfg$backend,
                     context = cfg$context_length, template = cfg$template, native = cfg$native_sha256,
                     seed = cfg$generation$seed, temperature = cfg$generation$temperature,
                     top_p = cfg$generation$top_p, limit = cfg$generation$max_tokens)
arms <- data.frame(s$models, s$performance[c("role", "cited", "abstentions", "invalid", "errors", "median")],
                   s$metrics[c("admissible", "median_seconds")])
pairs <- data.frame(index = seq_len(nrow(cases)), cases, choice = choices, score = delta,
                    challenger_side = ifelse(flip, "A", "B"),
                    current_status = current$status, current_text = current$display,
                    current_seconds = current$seconds, challenger_status = challenger$status,
                    challenger_text = challenger$display, challenger_seconds = challenger$seconds)
blocks <- list(table_block("result", result), table_block("arms", arms), table_block("pairs", pairs))
if (!is.null(s$controls)) {
  check <- data.frame(case_id = controls$case_id, s$controls)
  blocks$controls <- table_block("controls", check)
}
if (!is.null(extra)) {
  blocks$agreement <- table_block("agreement", data.frame(record = extra$id, extra$agreement))
  blocks$layers <- table_block("layers", extra$layers)
}
page <- file.path(out, "topics.html")
write_page(page, assets, "topics", blocks, c("style.css", "topics.css"))
cat("Private topic viewer ready in", page, "\n")
