# Compare the two pinned models at the end of the same raw development inputs.
library(relm)
source("study.R")
source("diagnostics.R")
source("diagnostic-plots.R")
args <- commandArgs(TRUE)
if (length(args) != 4L) stop("Usage: Rscript compare-models.R RUN_DIR CURRENT.gguf CHALLENGER.gguf NEW_DIR")
if (file.exists(args[4])) stop("Use a new report directory.")
study <- read_study(args[1])
protocol <- study$protocol
registry <- read.csv(system.file("models.csv", package = "relm"))
pins <- registry[match(protocol$models$alias, registry$alias), ]
stopifnot(identical(protocol$backend, "cpu"), protocol$context_length == 512L,
          identical(protocol$models$sha256, pins$sha256),
          identical(unname(file_hashes(args[2:3])), protocol$models$sha256),
          identical(unname(file_hashes(getLoadedDLLs()[["relm"]][["path"]])), protocol$native_sha256))
cases <- study$cases
dev <- head(which(cases$split == "development"), 2L)
if (!length(dev)) stop("The diagnostic uses development inputs.")
inputs <- setNames(cases$text_a[dev], cases$case_id[dev])
started <- Sys.time()
sources <- file_hashes(c("compare-models.R", "study.R", "diagnostics.R", "diagnostic-plots.R"))
inspect <- function(path, role) {
  expected <- readRDS(file.path(args[1], paste0(role, "-model.rds")))
  m <- llm(path, backend = "cpu", context_length = 512L)
  on.exit(close(m))
  info <- unclass(summary(m))
  fields <- c("architecture", "layers", "hidden_size", "vocab_size", "quantization", "context_length", "backend")
  if (!identical(info[fields], expected[fields]) || info$architecture != "qwen2" ||
      !identical(normalizePath(info$path), normalizePath(path)))
    stop("Loaded model differs from the recorded Qwen setup.")

  ids <- lapply(inputs, function(x) {
    tokens <- llm_tokens(m, x)
    if (!identical(llm_tokens(m, tokens, decode = TRUE), x)) stop("Raw input did not round-trip.")
    tokens
  })
  sites <- c(1L, 6L, 12L, 18L, info$layers)
  tr <- llm_trace(m, unname(inputs), layers = sites, positions = "last", components = "residual")
  slices <- lapply(sites, function(layer) as.matrix(tr, layer = layer))
  names(slices) <- sites
  profile <- layer_diagnostics(slices, ids, info$hidden_size)
  list(ids = ids, profile = profile, top = llm_logits(m, unname(inputs), top = 8L))
}

a <- inspect(args[2], "current")
b <- inspect(args[3], "challenger")
paired <- compare_heads(a$ids, b$ids, a$top, b$top)
stopifnot(identical(unname(file_hashes(args[2:3])), protocol$models$sha256),
          identical(file_hashes(names(sources)), sources))
profile <- rbind(data.frame(role = "current", a$profile), data.frame(role = "challenger", b$profile))
# Preserve the original two-site CSV and its model / layer / prompt order.
legacy <- profile[profile$layer %in% c(1L, 12L), c("role", "case_id", "layer", "width", "rms")]
legacy <- legacy[order(legacy$role == "challenger", legacy$layer), ]
out <- args[4]
if (!dir.create(out, showWarnings = FALSE)) stop("Use a new report directory.")
write.csv(paired$tokens, file.path(out, "next-token.csv"), row.names = FALSE)
write.csv(legacy, file.path(out, "layer-profile.csv"), row.names = FALSE)
write.csv(profile, file.path(out, "layer-dynamics.csv"), row.names = FALSE)
write.csv(paired$summary, file.path(out, "token-agreement.csv"), row.names = FALSE)
plot_diagnostics(file.path(out, "diagnostics.pdf"), a$profile, b$profile,
                 paired$summary, protocol$models$alias, study$id)
plot_tokens(file.path(out, "next-token.pdf"), paired$tokens)
files <- c("next-token.csv", "layer-profile.csv", "layer-dynamics.csv", "token-agreement.csv",
           "diagnostics.pdf", "next-token.pdf")
saveRDS(list(study_id = study$id, inputs = inputs, current_ids = lapply(a$ids, unname),
             challenger_ids = lapply(b$ids, unname), pieces = lapply(a$ids, names),
             models = protocol$models, native_sha256 = protocol$native_sha256, started = started,
             source_sha256 = sources, output_sha256 = setNames(file_hashes(file.path(out, files)), files)),
        file.path(out, "alignment.rds"))
writeLines(c("complete", file_hashes(file.path(out, "alignment.rds"))), file.path(out, "STATUS"))
print(paired$summary, row.names = FALSE)
