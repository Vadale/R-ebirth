# Run from this example directory. Only read the trusted, versioned recording.
library(relm)
source("diagnostics.R")
source("diagnostic-plots.R")
args <- commandArgs(TRUE)
if (length(args) != 1L) stop("Usage: Rscript replay.R NEW_REPORT_DIR")
recorded <- file.path("..", "research-first-use", "recorded")
index <- read.table(file.path(recorded, "SHA256SUMS"), col.names = c("hash", "file"))
files <- c("all-results.rds", "direct-comparison.rds", "explicit-comparison.rds",
           "construction.rds", "capture-summary.csv")
stopifnot(identical(unname(tools::sha256sum(file.path(recorded, files))), index$hash[match(files, index$file)]))
read_record <- function(file) readRDS(file.path(recorded, file))
runs <- read_record("all-results.rds")
replay <- function(id) {
  a <- runs[[paste0(id, "-original")]]
  b <- runs[[paste0(id, "-addition")]]
  zero <- runs[[paste0(id, "-zero")]]
  observed <- read_record(paste0(id, "-comparison.rds"))
  paired <- llm_compare(a$first, b$first, attr(observed, "context"), layer = 12L)
  stopifnot(isTRUE(attr(paired, "alignment")$matched), identical(paired$difference, observed$difference))
  common <- seq_len(min(length(a$ids), length(b$ids)))
  differences <- common[a$ids[common] != b$ids[common]]
  first <- if (length(differences)) differences[1L] else NA_integer_
  equal_prefix <- if (is.na(first)) length(common) else first - 1L
  acknowledged <- b$timeline[b$timeline$intervention == 1L & b$timeline$coef == 1, , drop = FALSE]
  stopifnot(nrow(acknowledged) > 0L)
  summary <- data.frame(prompt = id, original_tokens = length(a$ids), steered_tokens = length(b$ids),
    first_different_token = first, equal_generated_prefix = equal_prefix,
    first_observed_unit_coefficient_state = acknowledged$state_id[1L],
    original_token_id = a$ids[first], steered_token_id = b$ids[first],
    zero_control_equal = identical(a$ids, zero$ids) && identical(a$text, zero$text),
    first_state_residual_l2 = sqrt(sum(paired$difference^2)))
  moves <- largest_changes(paired)
  list(summary = summary, changes = data.frame(prompt = id, source_pos = a$first$step$source_pos, moves))
}
prompts <- c("direct", "explicit")
observations <- lapply(setNames(prompts, prompts), replay)
results <- do.call(rbind, lapply(observations, "[[", "summary"))
changes <- lapply(observations, "[[", "changes")
captures <- read_record("construction.rds")
labels <- read.csv(file.path(recorded, "capture-summary.csv"))
# Rows are separate end-of-prompt observations within one model and one layer.
aligned <- lapply(seq_along(captures), function(i) {
  tr <- captures[[i]]
  stopifnot(all(tr$token_pos == labels$source_position[i]), identical(tr$neuron, seq_len(labels$rows[i])))
  as.matrix(tr, layer = 12L, component = "residual")
})
matrix <- do.call(rbind, aligned)
rownames(matrix) <- labels$prompt_id
pca <- prcomp(matrix, center = TRUE, scale. = FALSE)
scores <- data.frame(prompt = labels$prompt_id, position = labels$source_position, pca$x[, 1:2])
if (!dir.create(args[1], showWarnings = FALSE)) stop("Use a new report directory.")
write.csv(scores, file.path(args[1], "layer-pca.csv"), row.names = FALSE)
write.csv(results, file.path(args[1], "token-comparison.csv"), row.names = FALSE)
write.csv(do.call(rbind, changes), file.path(args[1], "coordinate-changes.csv"), row.names = FALSE)
plot_changes(file.path(args[1], "coordinate-changes.pdf"), changes)
report <- c("# Replay of the recorded intervention", "",
  "Qwen2.5 0.5B Q8_0, CPU, relm 0.4.0 recording, residual layer 12.",
  "The first unequal token is selected after the equal generated prefix.",
  "The first recorded state already has the static unit coefficient.",
  "See [the largest coordinate changes](coordinate-changes.pdf) at that first matched state.",
  "The signed differences in coordinate-changes.csv are steered minus baseline.",
  "A large displacement at the intervention site does not establish a causal role in the answer.",
  "", "```", capture.output(print(results, row.names = FALSE)), "```", "",
  "## Construction prompts", "",
  "PCA uses four end-of-prompt vectors. Source positions refer to each original prompt.",
  "Coordinate differences between conditions use the aligned first state only.",
  "", "```", capture.output(print(scores, row.names = FALSE)), "```")
writeLines(report, file.path(args[1], "replay.md"))
cat(report, sep = "\n")
