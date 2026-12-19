# Offline replay of one trusted, versioned experiment. Run from repository root.
recorded <- "examples/research-first-use/recorded"
assets <- "examples/experiment-replay"
manifest <- "8f037ccd41d3456388641a76bb70cba92f6d5066155191158432cfb080b6e7ce"
inputs <- c("all-results.rds", "direct-comparison.rds", "explicit-comparison.rds",
            "timings.csv", "settings.rds", "design.csv", "manual-review.csv")

divergence <- function(a, b) {
  common <- seq_len(min(length(a), length(b)))
  different <- which(a[common] != b[common])
  if (length(different)) return(different[1L])
  if (length(a) != length(b)) stop("Unexpected unpaired end of recording.")
  NA_integer_
}

timeline <- function(run, coef) {
  t <- run$timeline
  events <- run$events
  n <- length(run$ids)
  # This particular fixture alternates one sampled ID with one text event.
  # The streaming API does not guarantee this relationship in general.
  stopifnot(n > 0L, n <= 48L, identical(t$state_id, seq_len(n)),
            identical(t$token_id, run$ids), identical(t$token_pos, seq_len(n)),
            identical(events$event, c(rep(c("token", "text"), n), "prompt_end")),
            identical(events$token_id[events$event == "token"], run$ids),
            identical(paste(events$text, collapse = ""), as.character(run$text)),
            all(t$source_pos == run$first$step$source_pos + seq_len(n) - 1L),
            all(t$steering_revision == 0L), all(t$applied_after_state == 0L),
            all(t$effective_source_pos == 1L))
  if (is.na(coef)) {
    stopifnot(all(is.na(t$coef)))
  } else {
    stopifnot(all(t$intervention == 1L), all(t$layer == 12L), all(t$coef == coef))
  }
  data.frame(id = t$token_id, piece = events$text[events$event == "text"],
             source = t$source_pos, elapsed = t$elapsed, coef = t$coef)
}

read_recording <- function(dir = recorded) {
  index <- file.path(dir, "SHA256SUMS")
  if (tools::sha256sum(index) != manifest) stop("Unexpected recording manifest.")
  sums <- read.table(index, col.names = c("sha", "file"))
  expected <- sums$sha[match(inputs, sums$file)]
  if (!identical(unname(tools::sha256sum(file.path(dir, inputs))), expected))
    stop("Recording digest mismatch.")
  runs <- readRDS(file.path(dir, "all-results.rds"))
  settings <- readRDS(file.path(dir, "settings.rds"))
  timings <- read.csv(file.path(dir, "timings.csv"))
  design <- read.csv(file.path(dir, "design.csv"))
  review <- read.csv(file.path(dir, "manual-review.csv"))
  stopifnot(nrow(review) == 6L, all(review$unsupported_city_assertion), !any(review$task_correct))
  stopifnot(identical(design$condition, c("original", "zero", "addition")),
            identical(design$coefficient, c(0L, 0L, 1L)))

  pair <- function(id) {
    keys <- paste(id, design$condition, sep = "-")
    a <- runs[[keys[1]]]
    z <- runs[[keys[2]]]
    b <- runs[[keys[3]]]
    observed <- readRDS(file.path(dir, paste0(id, "-comparison.rds")))
    context <- attr(observed, "context")
    prompt <- attr(a$first$trace, "prompts")
    source <- a$first$step$source_pos
    # Only the saved first-state comparison has paired, aligned coordinates.
    stopifnot(isTRUE(attr(observed, "alignment")$matched),
              identical(context$reference$settings, settings),
              identical(context$intervention$settings, settings),
              identical(context$reference$model_sha256, context$intervention$model_sha256),
              all(attr(observed, "source")$state_id == 1L),
              all(attr(observed, "source")$source_pos == source),
              all(observed$layer == 12L), all(observed$component == "residual"),
              identical(observed$neuron, seq_len(896L)),
              identical(observed$reference, a$first$trace$value),
              identical(observed$intervention, b$first$trace$value),
              identical(observed$difference, observed$intervention - observed$reference),
              identical(prompt, attr(b$first$trace, "prompts")),
              identical(prompt, attr(z$first$trace, "prompts")),
              identical(a$ids, z$ids), identical(a$text, z$text),
              identical(a$first$trace$value, z$first$trace$value),
              identical(a$first$logits, z$first$logits))
    logits <- attr(observed, "outputs")$logits
    tokens <- rbind(a$first$logits, b$first$logits)
    prob <- data.frame(id = logits$token_id, piece = tokens$token[match(logits$token_id, tokens$token_id)],
                       reference = logits$reference_prob, intervention = logits$intervention_prob)
    times <- timings$seconds[match(paste0("generate_", keys), timings$step)]
    ends <- vapply(runs[keys], function(x) tail(x$events$finish_reason, 1L), character(1))
    stopifnot(all(is.finite(times)), !anyNA(prob$piece), all(ends %in% c("stop", "length")))
    first <- divergence(a$ids, b$ids)
    list(first = first, source = source,
         meta = data.frame(prompt, source, first, model = context$reference$model_sha256,
                           version = settings$relm_version, seed = settings$seed,
                           temperature = settings$temperature, top_p = settings$top_p,
                           context = settings$context_length, limit = settings$max_tokens),
         conditions = data.frame(design, seconds = times, finish = ends),
         original = timeline(a, NA_real_), zero = timeline(z, 0), addition = timeline(b, 1),
         prob = prob, residual = observed[order(-abs(observed$difference), observed$neuron),
                                       c("neuron", "reference", "intervention", "difference")])
  }
  list(direct = pair("direct"), explicit = pair("explicit"))
}

# Only selected columns enter the file. Encode strings before embedding inert
# tab-separated data so recorded text cannot become markup or split a row.
table_block <- function(id, x) {
  columns <- lapply(x, function(col) {
    if (is.character(col)) return(URLencode(enc2utf8(col), reserved = TRUE, repeated = TRUE))
    if (is.double(col)) return(ifelse(is.na(col), "", sprintf("%.17g", col)))
    ifelse(is.na(col), "", as.character(col))
  })
  c(sprintf('<script type="text/plain" id="%s">', id), paste(names(x), collapse = "\t"),
    do.call(paste, c(columns, sep = "\t")), "</script>")
}

build <- function(out) {
  if (file.exists(out)) stop("Choose a new file.")
  study <- read_recording()
  read_asset <- function(name) readLines(file.path(assets, name), encoding = "UTF-8")
  blocks <- list()
  for (id in names(study)) {
    for (field in c("meta", "conditions", "original", "zero", "addition", "prob", "residual")) {
      blocks[[length(blocks) + 1L]] <- table_block(paste(id, field, sep = "-"), study[[id]][[field]])
    }
  }
  parts <- list("@@STYLE@@" = read_asset("style.css"), "@@DATA@@" = unlist(blocks),
                "@@SCRIPT@@" = read_asset("viewer.js"))
  template <- read_asset("viewer.html")
  stopifnot(all(vapply(names(parts), function(k) sum(template == k) == 1L, logical(1))))
  lines <- unlist(lapply(template, function(line) if (line %in% names(parts)) parts[[line]] else line))
  writeLines(lines, out, useBytes = TRUE)
}

if (sys.nframe() == 0L) {
  args <- commandArgs(TRUE)
  if (length(args) != 1L) stop("Usage: Rscript --vanilla examples/experiment-replay/build.R NEW.html")
  build(args[1])
}
