# Run from this example directory. Inference is local and sequential.
library(relm)
if (!requireNamespace("jsonlite", quietly = TRUE)) stop("Install jsonlite to read labels.")
args <- commandArgs(TRUE)
if (length(args) != 4L) stop("Usage: Rscript run.R CASES.csv CURRENT.gguf CHALLENGER.gguf NEW_RUN_DIR")
cases <- read.csv(args[1], colClasses = "character", na.strings = character())
fields <- c("case_id", "group_id", "split", "doc_a", "text_a", "doc_b", "text_b")
stopifnot(identical(names(cases), fields), nrow(cases) >= 1L, nrow(cases) <= 64L,
          all(nzchar(trimws(as.matrix(cases)))), !anyDuplicated(cases$case_id),
          all(cases$split %in% c("development", "validation", "heldout")),
          all(nchar(c(cases$text_a, cases$text_b), type = "bytes") <= 1024L),
          all(grepl("^[A-Za-z0-9_-]{1,24}$", c(cases$case_id, cases$doc_a, cases$doc_b))),
          all(cases$doc_a != cases$doc_b))
one_split <- function(groups) all(vapply(split(cases$split, groups), function(x) length(unique(x)) == 1L, TRUE))
stopifnot(one_split(cases$group_id))
docs <- rbind(data.frame(id = cases$doc_a, text = cases$text_a, group = cases$group_id),
              data.frame(id = cases$doc_b, text = cases$text_b, group = cases$group_id))
stopifnot(!anyDuplicated(unique(docs)$id),
          !anyDuplicated(unique(docs[c("text", "group")])$text))

model_files <- normalizePath(args[2:3], mustWork = TRUE)
aliases <- c(current = "qwen2.5-0.5b-instruct-q8_0", challenger = "qwen2.5-1.5b-instruct-q4_k_m")
registry <- read.csv(system.file("models.csv", package = "relm"))
pins <- registry[match(aliases, registry$alias), ]
stopifnot(identical(unname(tools::sha256sum(model_files)), pins$sha256),
          all(file.size(model_files) == pins$size_bytes))
out <- args[4]
if (!dir.create(out, showWarnings = FALSE)) stop("Use a new run directory with an existing parent.")
schema <- paste(readLines("label.schema.json"), collapse = "\n")
schemas <- vapply(seq_len(nrow(cases)), function(i) {
  # Input IDs have already passed the restricted ASCII identifier check.
  with_a <- sub("{{doc_a}}", cases$doc_a[i], schema, fixed = TRUE)
  sub("{{doc_b}}", cases$doc_b[i], with_a, fixed = TRUE)
}, "")
seed <- 3107L
generation <- list(chat = TRUE, temperature = 0, top_p = 1, seed = seed,
                   max_tokens = 96L)
prompt <- function(x) {
  paste("Give the two records a short shared topic label. Cite one supporting document ID exactly.",
        paste("Use evidence_ref", x$doc_a, "or", x$doc_b, "for a supported label."),
        'If they have no clear shared topic, return {"label":"","evidence_ref":""}.',
        paste0("[", x$doc_a, "] ", x$text_a), paste0("[", x$doc_b, "] ", x$text_b), sep = "\n")
}
prompts <- vapply(seq_len(nrow(cases)), function(i) prompt(cases[i, ]), "")
names(prompts) <- cases$case_id
write.csv(cases, file.path(out, "cases.csv"), row.names = FALSE)
build <- list(relm = as.character(packageVersion("relm")), R = R.version.string,
              native_sha256 = unname(tools::sha256sum(getLoadedDLLs()[["relm"]][["path"]])),
              input_sha256 = unname(tools::sha256sum(args[1])),
              cases_sha256 = unname(tools::sha256sum(file.path(out, "cases.csv"))),
              source_sha256 = tools::sha256sum(c("run.R", "review.R", "label.schema.json")),
              models = pins[c("alias", "sha256", "size_bytes")], generation = generation,
              prompts = prompts, schemas = setNames(schemas, cases$case_id), context_length = 512L, backend = "cpu",
              template = "Embedded GGUF with relm's Qwen chat formatter",
              cost_scope = "Wall seconds per call; native peak memory and actual thread count unavailable")
saveRDS(build, file.path(out, "protocol.rds"))

attempt <- function(handle, i) {
  started <- proc.time()[["elapsed"]]
  result <- tryCatch(do.call(llm_generate, c(list(m = handle, prompt = unname(prompts[i]),
                                                  schema = schemas[[i]]), generation)),
                     error = identity)
  seconds <- proc.time()[["elapsed"]] - started
  if (inherits(result, "error")) {
    return(list(status = "error", seconds = seconds, class = class(result)[1],
                message = conditionMessage(result), reason = result$reason, partial_bytes = result$partial_bytes,
                generated_tokens = result$generated_tokens, seed = result$seed))
  }
  value <- jsonlite::fromJSON(result[[1]], simplifyVector = FALSE)
  abstained <- identical(value$label, "") && identical(value$evidence_ref, "")
  cited <- nzchar(trimws(value$label)) &&
    value$evidence_ref %in% c(cases$doc_a[i], cases$doc_b[i])
  status <- if (abstained) "review" else if (cited) "cited" else "invalid_evidence"
  list(status = status, seconds = seconds, text = result[[1]], seed = attr(result, "seed"), label = value)
}

run_model <- function(k) {
  role <- names(aliases)[k]
  model <- llm(model_files[k], backend = "cpu", context_length = 512L)
  on.exit(close(model))
  info <- summary(model)
  stopifnot(identical(normalizePath(info$path), model_files[k]), info$backend == "cpu",
            info$context_length == 512, info$architecture == "qwen2")
  provenance <- unclass(info)[c("architecture", "parameters", "layers", "hidden_size", "vocab_size",
                                "quantization", "context_length", "backend")]
  # llm_tokens returns the user's text without the chat wrapper or special tokens.
  provenance$user_token_ids <- lapply(prompts, function(x) unname(llm_tokens(model, x)))
  saveRDS(provenance, file.path(out, paste0(role, "-model.rds")))
  answers <- vector("list", nrow(cases))
  names(answers) <- cases$case_id
  for (i in seq_len(nrow(cases))) {
    answers[[i]] <- attempt(model, i)
    saveRDS(answers, file.path(out, paste0(role, "-attempts.rds")))
  }
  # Use a development case for controls. Held-out cases only enter the paired comparison.
  dev <- which(cases$split == "development")
  if (k == 1L && length(dev)) {
    i <- dev[1L]
    control <- list(repeat_run = attempt(model, i))
    # Independent construction texts: contrast concrete labels against vague labels.
    texts <- c("Topic: railway repairs", "Topic: general matters",
               "Topic: bread baking", "Topic: various things")
    tr <- llm_trace(model, texts, layers = 12L, positions = "last", components = "residual", spill = FALSE)
    mat <- as.matrix(tr, layer = 12L)
    stopifnot(nrow(mat) == 4L, ncol(mat) == info$hidden_size, all(is.finite(mat)))
    delta <- ((mat[1, ] - mat[2, ]) + (mat[3, ] - mat[4, ])) / 2
    norm <- sqrt(sum(delta^2))
    stopifnot(is.finite(norm), norm > sqrt(.Machine$double.eps))
    direction <- delta / norm
    for (coef in c(0, 1)) {
      handle <- llm_steer(model, layer = 12L, direction = direction, coef = coef)
      control[[paste0("coefficient_", coef)]] <- tryCatch(attempt(handle, i), finally = close(handle))
    }
    saveRDS(list(case_id = cases$case_id[i], base = answers[[i]], runs = control,
                 construction_text = texts, separate_trace = tr, layer = 12L, direction = direction),
            file.path(out, "development-controls.rds"))
  }
  stopifnot(identical(unname(tools::sha256sum(model_files[k])), pins$sha256[k]))
}
for (k in seq_along(aliases)) run_model(k)
writeLines("complete", file.path(out, "STATUS"))
