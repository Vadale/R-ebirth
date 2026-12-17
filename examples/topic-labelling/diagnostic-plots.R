# Embed fonts when Cairo is available. Stock R's PDF device also works headlessly.
open_pdf <- function(path, width, height) {
  if (capabilities("cairo")) {
    cairo_pdf(path, width = width, height = height, onefile = TRUE)
  } else {
    pdf(path, width = width, height = height, useDingbats = FALSE)
  }
}

# Each column has its own layer grid and scale.
plot_diagnostics <- function(path, current, challenger, agreement, models, study_id) {
  open_pdf(path, width = 10, height = 10)
  on.exit(dev.off())
  ink <- "#173952"
  teal <- "#00776B"
  rust <- "#B54B24"
  par(mfrow = c(4, 2), oma = c(3, 1, 6, 1), mar = c(2.2, 4.5, 2, 1),
      las = 1, bty = "n", col.axis = ink, col.main = ink, col.lab = ink, cex = 0.88)
  for (i in seq_len(nrow(agreement))) {
    row <- agreement[i, ]
    for (field in c("rms", "distance", "cosine", "pca")) {
      for (j in 1:2) {
        profile <- if (j == 1) current else challenger
        x <- profile[profile$case_id == row$case_id, ]
        title <- switch(field, rms = paste(models[j], "- RMS"),
                        distance = "L2 from previous sampled layer",
                        cosine = "Cosine with previous sampled layer",
                        pca = "Centered PCA scores")
        y <- if (field == "pca") cbind(x$pc1, x$pc2) else as.matrix(x[field])
        if (!any(is.finite(y))) {
          plot.new()
          graphics::title(main = title)
          text(0.5, 0.5, "Unavailable", col = ink)
          next
        }
        limits <- if (field == "cosine") c(-1, 1) else range(c(0, y), finite = TRUE)
        plot(range(x$layer), limits, type = "n", xaxt = "n", main = title, xlab = "", ylab = "")
        axis(1, at = x$layer)
        abline(h = 0, col = "#C7D6E0")
        matlines(x$layer, y, type = "o", col = c(teal, rust), lty = 1:2, pch = c(16, 17), lwd = 2)
        if (field == "pca") {
          shares <- c(x$share1[1], x$share2[1])
          labels <- ifelse(is.na(shares), "n/a", sprintf("%.1f%%", 100 * shares))
          mtext(paste("PC1 (solid)", labels[1], "   PC2 (dashed)", labels[2]), side = 1, line = 2)
        }
      }
    }
    mtext(paste("Development case", row$case_id, " /  raw input at position",
                current$position[current$case_id == row$case_id][1]), outer = TRUE,
          line = 3.5, font = 2, cex = 1.15, col = ink)
    mtext(sprintf("Top choice %s   |   %d of 8 shared   |   Top-eight mass %.1f%% vs %.1f%%",
                  if (row$top1_equal) "agrees" else "differs", row$shared,
                  100 * row$mass_current, 100 * row$mass_challenger),
          outer = TRUE, line = 1.7, col = ink)
    mtext(paste("Layer numbers and PCA axes are model-specific.   Study", substr(study_id, 1, 16)),
          side = 1, outer = TRUE, line = 1.6, cex = 0.8, col = ink)
  }
}

# A segment is defined only for two observed endpoints. Missing head entries
# have no plotted probability, even when the other model ranks that ID first.
plot_pairs <- function(labels, reference, alternative, limits, title) {
  row <- rev(seq_along(labels))
  plot(limits, range(row), type = "n", yaxt = "n", xlab = "", ylab = "", main = title)
  axis(2, at = row, labels = labels, tick = FALSE)
  abline(v = 0, col = "#C7D6E0")
  segments(reference, row, alternative, row, lwd = 2, col = "#758995")
  points(reference, row, pch = 16, col = "#173952")
  points(alternative, row, pch = 2, lwd = 1.5, cex = 1.3, col = "#B54B24")
}

plot_tokens <- function(path, tokens) {
  open_pdf(path, width = 8, height = 7)
  on.exit(dev.off())
  par(mar = c(5, 6, 5, 2), las = 1, bty = "n")
  for (id in unique(tokens$case_id)) {
    x <- tokens[tokens$case_id == id, ]
    x <- x[order(x$rank_current, x$rank_challenger), ]
    limits <- c(0, max(x$prob_current, x$prob_challenger, na.rm = TRUE))
    plot_pairs(x$token_id, x$prob_current, x$prob_challenger, limits,
               paste("Next-token probability by ID  / ", id))
    mtext("Circle: current     Triangle: challenger     One marker: outside the other top eight",
          side = 1, line = 3, cex = 0.9)
  }
}

plot_changes <- function(path, changes) {
  open_pdf(path, width = 9, height = 6)
  on.exit(dev.off())
  par(mfrow = c(1, 2), oma = c(2, 0, 3, 0), mar = c(3, 5, 2, 1), las = 1, bty = "n")
  limits <- range(unlist(lapply(changes, function(x) c(x$reference, x$intervention))))
  for (id in names(changes)) {
    x <- changes[[id]]
    plot_pairs(x$neuron, x$reference, x$intervention, limits, id)
  }
  mtext("Layer 12 residuals at the first aligned state", outer = TRUE, line = 1, font = 2)
  mtext("Coordinate ID by absolute change   |   Circle: baseline     Triangle: unit coefficient",
        side = 1, outer = TRUE, line = 0)
}
