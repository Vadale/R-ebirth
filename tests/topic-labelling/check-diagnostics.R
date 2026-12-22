# Ubuntu R release, base R only. Synthetic slices and the committed first states.
setwd("examples/topic-labelling")
source("diagnostics.R")
source("diagnostic-plots.R")
reject <- function(expr, message) {
  result <- tryCatch(force(expr), error = identity)
  stopifnot(inherits(result, "error"), grepl(message, conditionMessage(result), fixed = TRUE))
}

# Two independent coordinate axes with centered sums of squares 8 and 2.
x <- rbind(c(2, 0), c(0, 1), c(-2, 0), c(0, -1), c(0, 0))
ids <- list(first = c(a = 1L, b = 2L), second = c(c = 3L))
slices <- lapply(1:5, function(i) {
  m <- rbind(x[i, ], c(1, 1))
  rownames(m) <- c("1.2", "2.1")
  m
})
names(slices) <- c("1", "6", "12", "18", "24")
profile <- layer_diagnostics(slices, ids, 2L)
a <- subset(profile, case_id == "first")
b <- subset(profile, case_id == "second")
stopifnot(identical(a$layer, c(1L, 6L, 12L, 18L, 24L)), all(a$position == 2),
          isTRUE(all.equal(a$rms, c(2, 1, 2, 1, 0) / sqrt(2))),
          is.na(a$distance[1]), isTRUE(all.equal(a$distance[-1], c(rep(sqrt(5), 3), 1))),
          is.na(a$cosine[1]), is.na(a$cosine[5]), all(a$cosine[2:4] == 0),
          isTRUE(all.equal(abs(a$pc1), abs(x[, 1]))), isTRUE(all.equal(abs(a$pc2), abs(x[, 2]))),
          all(abs(a$share1 - 0.8) < 1e-12), all(abs(a$share2 - 0.2) < 1e-12),
          all(is.na(b$pc1)), all(is.na(b$pc2)), all(b$distance[-1] == 0),
          all(abs(b$cosine[-1] - 1) < 1e-12))
bad <- slices
bad[[2]] <- bad[[2]][2:1, ]
reject(layer_diagnostics(bad, ids, 2L), "positions")
reject(layer_diagnostics(slices, ids, 3L), "width")
bad <- slices
bad[[1]][1, 2] <- Inf
reject(layer_diagnostics(bad, ids, 2L), "finite")

# Same last ID does not imply the same prefix. Outside either head, probability is unknown.
top <- function(tokens) {
  data.frame(prompt_id = rep(1:2, each = 8), rank = 1:8, token_id = tokens,
             token = paste0("piece", tokens), logit = 8:1, prob = (8:1) / 100)
}
left <- top(c(1:8, 11:18))
right <- top(c(2:9, 21:28))
paired <- compare_heads(ids, ids, left, right[16:1, ])
first <- subset(paired$tokens, prompt_id == 1)
stopifnot(nrow(paired$tokens) == 25, all(paired$summary$shared == c(7, 0)),
          all(paired$summary$top1_equal == FALSE), all(abs(paired$summary$mass_current - 0.36) < 1e-12),
          all(is.na(first$prob_difference[first$token_id %in% c(1, 9)])),
          all(abs(first$prob_difference[first$token_id %in% 2:8] - 0.01) < 1e-12),
          is.na(paired$summary$mean_abs_gap[2]))
same <- compare_heads(ids, ids, left, left)
stopifnot(all(same$summary$shared == 8), all(same$summary$top1_equal), all(same$summary$mean_abs_gap == 0))
bad <- ids
bad[[1]][1] <- 9L
reject(compare_heads(ids, bad, left, right), "input tokens")
bad <- right
bad$token[1] <- "changed"
reject(compare_heads(ids, ids, left, bad), "pieces")
reject(compare_heads(ids, ids, left, right[-1, ]), "top eight")
bad <- right
bad$token_id[1] <- bad$token_id[2]
reject(compare_heads(ids, ids, left, bad), "top eight")
bad <- right
bad$prob[1] <- 1
reject(compare_heads(ids, ids, left, bad), "probabilities")

# With ranks shifted by one, seven common IDs gain .01 each. For the
# disjoint heads each unseen token can carry at most .01 in the other arm.
source("compare-quantizations.R")
bounds <- quantization_summary(paired)
stopifnot(identical(bounds$case_id, c("first", "second")),
          all(bounds$q8_id == c(1L, 11L)), all(bounds$q4_id == c(2L, 21L)),
          identical(bounds$q8_token, c("piece1", "piece11")),
          identical(bounds$q4_token, c("piece2", "piece21")),
          all(bounds$q8_prob == .08), all(bounds$q4_prob == .08),
          all(abs(bounds$tv_lower - c(.07, .28)) < 1e-12),
          all(abs(bounds$tv_upper - c(.72, 1)) < 1e-12))
# Equal truncated heads leave .64 unobserved. Full mass removes that ambiguity.
equal <- quantization_summary(same)
stopifnot(all(equal$tv_lower == 0), all(abs(equal$tv_upper - .64) < 1e-12))
flat <- left
flat$prob <- 1 / 8
complete <- quantization_summary(compare_heads(ids, ids, flat, flat))
stopifnot(all(complete$tv_lower == 0), all(complete$tv_upper == 0))
# Changing the leader on a complete head moves exactly .20 of the mass.
peaked <- flat
peaked$prob <- c(.50, .30, .10, .05, .02, .01, .01, .01)
swapped <- peaked
swapped$token_id[1:2] <- 2:1
swapped$token[1:2] <- c("piece2", "piece1")
change <- quantization_summary(compare_heads(ids, ids, peaked, swapped))
stopifnot(abs(change$tv_lower[1] - .20) < 1e-12, abs(change$tv_upper[1] - .20) < 1e-12,
          change$tv_lower[2] == 0, abs(change$tv_upper[2]) < 1e-12)
reject(check_quantizations(c("study.R", "study.R")), "GGUF")
reject(check_quantizations(c("study.R", "diagnostics.R")), "GGUF")

# Identical top eight and duplicate display strings hide a swap in the tail.
# Only IDs 9 and 10 change, by 4/64 each. A rank-based comparison gives zero.
vocab <- data.frame(prompt_id = 1L, rank = 1:10, token_id = 1:10,
                    token = c(paste0("piece", 1:8), "\u2400", "\u2400"),
                    prob = c(rep(7, 8), 6, 2) / 64)
vocab$logit <- log(vocab$prob)
other <- vocab
other$token_id[9:10] <- 10:9
eight <- head(vocab, 8L)
p <- probabilities_by_id(vocab, 10L, eight)
q <- probabilities_by_id(other, 10L, eight)
stopifnot(identical(p, vocab$prob), identical(q[9:10], c(2, 6) / 64))
limits <- data.frame(case_id = c("swap", "same"), tv_lower = 0, tv_upper = 1 / 8)
current <- list(swap = p, same = p)
challenger <- list(swap = q, same = p)
stopifnot(all(full_tv(limits, current, challenger) == c(1 / 16, 0)))
reject(full_tv(limits, current, rev(challenger)), "case")
reject(full_tv(limits, current, list(swap = q[-1], same = p)), "size")
reject(full_tv(transform(limits, tv_upper = 0), current, challenger), "bounds")
reject(full_tv(transform(limits, tv_lower = 1 / 8), current, challenger), "bounds")
reject(probabilities_by_id(vocab[-10, ], 10L, eight), "vocabulary")
for (id in c(9L, 11L, NA_integer_)) {
  bad <- vocab
  bad$token_id[10] <- id
  reject(probabilities_by_id(bad, 10L, eight), "vocabulary")
}
for (value in c(-1, Inf, NaN, 0, 1)) {
  bad <- vocab
  bad$prob[10] <- value
  reject(probabilities_by_id(bad, 10L, eight), "probabilities")
}
reject(probabilities_by_id(vocab, 10L, eight[8:1, ]), "top eight")
reject(probabilities_by_id(transform(vocab, prompt_id = 2L), 10L, eight), "vocabulary")
reject(probabilities_by_id(transform(vocab, rank = 10:1), 10L, eight), "vocabulary")
reject(probabilities_by_id(transform(vocab, prob = rev(prob)), 10L, eight), "probabilities")
reject(run_quantizations(c("a", "b", "out", "--unknown")), "Usage")
reject(run_quantizations(c("a", "b", "--full")), "Usage")
reject(run_quantizations(c("study.R", "diagnostics.R", tempfile(), "--full")), "GGUF")
cat("Full-vocabulary TV checks passed.\n")

# The original comparison contains both positive and negative signed changes.
recorded <- "../research-first-use/recorded"
index <- read.table(file.path(recorded, "SHA256SUMS"), col.names = c("sha", "file"))
name <- "direct-comparison.rds"
path <- file.path(recorded, name)
stopifnot(tools::sha256sum(path) == index$sha[index$file == name])
comparison <- readRDS(path)
moves <- largest_changes(comparison)
stopifnot(nrow(moves) == 8, moves$neuron[1] == 495, moves$difference[1] < 0,
          any(moves$difference > 0), all(diff(abs(moves$difference)) <= 0))
attr(comparison, "alignment")$matched <- FALSE
reject(largest_changes(comparison), "aligned")

# Smoke-test the same graphics code used by the example, including no PCA axes.
pdf_file <- tempfile(fileext = ".pdf")
plot_diagnostics(pdf_file, profile, profile, paired$summary, c("Current", "Challenger"), "fixture")
plot_tokens(tempfile(fileext = ".pdf"), paired$tokens)
plot_changes(tempfile(fileext = ".pdf"), list(direct = moves, explicit = moves))
stopifnot(file.size(pdf_file) > 0, is.null(dev.list()))
cat("Layer and model comparison checks passed.\n")
