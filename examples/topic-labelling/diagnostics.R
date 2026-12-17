# One trajectory per raw input, entirely inside one model's residual stream.
layer_diagnostics <- function(slices, ids, width) {
  layers <- as.integer(names(slices))
  positions <- paste(seq_along(ids), lengths(ids), sep = ".")
  stopifnot(length(layers) == length(slices), length(layers) >= 3L, all(diff(layers) > 0))
  for (m in slices) {
    if (!identical(rownames(m), positions)) stop("Unexpected prompt order or token positions.")
    if (ncol(m) != width) stop("Unexpected residual width.")
    if (!all(is.finite(m))) stop("Expected finite residuals.")
  }
  do.call(rbind, lapply(seq_along(ids), function(i) {
    x <- do.call(rbind, lapply(slices, function(m) m[i, ]))
    norm <- sqrt(rowSums(x^2))
    from <- x[-nrow(x), , drop = FALSE]
    to <- x[-1L, , drop = FALSE]
    denom <- norm[-length(norm)] * norm[-1L]
    cosine <- rowSums(from * to) / denom
    cosine[denom == 0] <- NA_real_

    # Center across sampled depths. A constant trajectory has no PCA axes.
    fit <- prcomp(x, center = TRUE, scale. = FALSE, rank. = 2L)
    variance <- fit$sdev^2
    scores <- fit$x[, 1:2, drop = FALSE]
    share <- variance[1:2] / sum(variance)
    absent <- variance[1:2] <= max(variance) * .Machine$double.eps
    scores[, absent] <- NA_real_
    share[absent] <- NA_real_
    data.frame(case_id = names(ids)[i], position = length(ids[[i]]), layer = layers,
               width = width, rms = sqrt(rowMeans(x^2)),
               previous_layer = c(NA_integer_, head(layers, -1L)),
               distance = c(NA_real_, sqrt(rowSums((to - from)^2))),
               cosine = c(NA_real_, cosine), pc1 = scores[, 1], pc2 = scores[, 2],
               share1 = share[1], share2 = share[2], row.names = NULL)
  }))
}

check_head <- function(x, n) {
  x <- x[order(x$prompt_id, x$rank), ]
  if (anyNA(x) || !identical(x$prompt_id, rep(seq_len(n), each = 8L)) ||
      !identical(x$rank, rep(1:8, n)) || anyDuplicated(x[c("prompt_id", "token_id")]))
    stop("Expected eight unique tokens per prompt in the top eight.")
  for (i in seq_len(n)) {
    p <- x$prob[x$prompt_id == i]
    if (any(p < 0) || any(diff(p) > 0) || sum(p) > 1 + 1e-12)
      stop("Invalid top-eight probabilities.")
  }
}

compare_heads <- function(current_ids, challenger_ids, current, challenger) {
  # Named integer vectors check token pieces as well as IDs, including the prefix.
  if (!identical(current_ids, challenger_ids)) stop("The raw input tokens differ.")
  n <- length(current_ids)
  check_head(current, n)
  check_head(challenger, n)
  pieces <- unique(rbind(current[c("token_id", "token")], challenger[c("token_id", "token")]))
  if (anyDuplicated(pieces$token_id)) stop("Shared output IDs have different token pieces.")

  pair <- merge(current, challenger, by = c("prompt_id", "token_id"),
                suffixes = c("_current", "_challenger"), all = TRUE)
  pair$case_id <- names(current_ids)[pair$prompt_id]
  pair$prob_difference <- pair$prob_challenger - pair$prob_current
  summary <- do.call(rbind, lapply(seq_len(n), function(i) {
    x <- pair[pair$prompt_id == i, ]
    gaps <- na.omit(x$prob_difference)
    data.frame(case_id = names(current_ids)[i],
               top1_equal = which(x$rank_current == 1L) == which(x$rank_challenger == 1L),
               shared = length(gaps), mass_current = sum(x$prob_current, na.rm = TRUE),
               mass_challenger = sum(x$prob_challenger, na.rm = TRUE),
               mean_abs_gap = if (length(gaps)) mean(abs(gaps)) else NA_real_)
  }))
  list(tokens = pair, summary = summary)
}

# Only use matched, same-model coordinates returned by llm_compare().
largest_changes <- function(comparison) {
  if (!inherits(comparison, "relm_comparison") ||
      !isTRUE(attr(comparison, "alignment")$matched) || any(!is.finite(comparison$difference)))
    stop("Expected an aligned comparison.")
  order_by_change <- order(-abs(comparison$difference), comparison$neuron)
  as.data.frame(comparison)[head(order_by_change, 8L), ]
}
