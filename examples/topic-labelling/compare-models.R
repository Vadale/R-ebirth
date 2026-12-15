# Compare the two pinned models at the end of the same raw development inputs.
library(relm)
args <- commandArgs(TRUE)
if (length(args) != 4L) stop("Usage: Rscript compare-models.R RUN_DIR CURRENT.gguf CHALLENGER.gguf NEW_DIR")
if (!identical(readLines(file.path(args[1], "STATUS")), "complete")) stop("Incomplete run.")
protocol <- readRDS(file.path(args[1], "protocol.rds"))
cases_path <- file.path(args[1], "cases.csv")
stopifnot(identical(unname(tools::sha256sum(cases_path)), protocol$cases_sha256),
          identical(unname(tools::sha256sum(args[2:3])), protocol$models$sha256),
          identical(unname(tools::sha256sum(getLoadedDLLs()[["relm"]][["path"]])), protocol$native_sha256))
cases <- read.csv(cases_path, colClasses = "character", na.strings = character())
dev <- head(which(cases$split == "development"), 2L)
if (!length(dev)) stop("The diagnostic uses development inputs.")
inputs <- setNames(cases$text_a[dev], cases$case_id[dev])
inspect <- function(path) {
  m <- llm(path, backend = "cpu", context_length = 512L)
  on.exit(close(m))
  ids <- lapply(inputs, function(x) unname(llm_tokens(m, x)))
  sites <- c(1L, 12L)
  tr <- llm_trace(m, unname(inputs), layers = sites, positions = "last", components = "residual")
  profile <- do.call(rbind, lapply(sites, function(layer) {
    x <- as.matrix(tr, layer = layer)
    stopifnot(identical(rownames(x), paste(seq_along(ids), lengths(ids), sep = ".")),
              ncol(x) == m$hidden_size, all(is.finite(x)))
    data.frame(case_id = names(inputs), layer = layer, width = ncol(x), rms = sqrt(rowMeans(x^2)))
  }))
  list(ids = ids, profile = profile, top = llm_logits(m, unname(inputs), top = 8L))
}
a <- inspect(args[2])
b <- inspect(args[3])
if (!identical(a$ids, b$ids)) stop("The token IDs of the raw inputs differ.")
pair <- merge(a$top, b$top, by = c("prompt_id", "token_id"), suffixes = c("_current", "_challenger"), all = TRUE)
both <- !is.na(pair$rank_current) & !is.na(pair$rank_challenger)
if (!identical(pair$token_current[both], pair$token_challenger[both]))
  stop("Shared output IDs have different token pieces.")
pair$case_id <- names(inputs)[pair$prompt_id]
pair$prob_difference <- pair$prob_challenger - pair$prob_current
profile <- rbind(data.frame(role = "current", a$profile), data.frame(role = "challenger", b$profile))
if (!dir.create(args[4], showWarnings = FALSE)) stop("Use a new report directory.")
write.csv(pair, file.path(args[4], "next-token.csv"), row.names = FALSE)
write.csv(profile, file.path(args[4], "layer-profile.csv"), row.names = FALSE)
saveRDS(list(inputs = inputs, current_ids = a$ids, challenger_ids = b$ids,
             models = protocol$models, native_sha256 = protocol$native_sha256),
        file.path(args[4], "alignment.rds"))
print(profile, row.names = FALSE)
