# Run from the example directory with the same arguments as review.R.
# Use the study's verified scoring rule, settings and in-memory attempts.
source("review.R")
stopifnot(plan$groups == group_count, all(attempts$status %in% statuses),
          all(is.finite(attempts$seconds)), all(attempts$seconds >= 0))

performance_row <- function(arm) {
  count <- function(status) sum(arm$status == status)
  q <- unname(quantile(arm$seconds, c(0.25, 0.5, 0.75)))
  data.frame(role = arm$role[1], attempts = nrow(arm), cited = count("cited"),
             abstentions = count("review"), invalid = count("invalid_evidence"),
             errors = count("error"), p25 = q[1], median = q[2], p75 = q[3])
}
performance <- rbind(performance_row(current), performance_row(challenger))
outcomes <- data.frame(wins = sum(delta[held] == 1, na.rm = TRUE),
                       ties = sum(delta[held] == 0, na.rm = TRUE),
                       losses = sum(delta[held] == -1, na.rm = TRUE),
                       insufficient = sum(choices[held] == "insufficient"),
                       blank = sum(choices[held] == ""))
control_table <- NULL
if (plan$controls) {
  records <- c(list(base), controls$runs)
  control_table <- data.frame(control = c("Baseline", "Repeat", "Coefficient 0", "Coefficient 1"),
                             status = vapply(records, "[[", "", "status"),
                             seconds = vapply(records, "[[", 0, "seconds"),
                             vs_baseline = c("-", vapply(controls$runs, same, "")), row.names = NULL)
}

# Select aggregate results and public settings explicitly. Keep the private
# protocol, original documents, free-text errors and answer key in the study.
models <- protocol$models[c("alias", "sha256")]
models$quantization <- vapply(c("current", "challenger"), function(role) {
  readRDS(file.path(run, paste0(role, "-model.rds")))$quantization
}, "")
s <- list(id = study$id, decision = decision, groups = group_count, completed = sum(!is.na(delta[held])),
          estimate = if (anyNA(interval)) NA_real_ else mean(group_means), interval = interval,
          plan_id = protocol$plan_id, rule = rule,
          limits = settings[c("min_gain", "min_valid", "max_median_seconds", "max_calls")],
          outcomes = outcomes, metrics = metrics, performance = performance, controls = control_table,
          coverage = plan$coverage, reachable = plan$reachable, models = models,
          settings = protocol[c("R", "relm", "jsonlite", "backend", "context_length", "template",
                                "native_sha256", "generation")])
dest <- file.path(out, "summary")
if (!dir.create(dest)) stop("Could not create the summary directory.")
write.csv(performance, file.path(dest, "performance.csv"), row.names = FALSE)
write.csv(data.frame(study_id = s$id, decision = decision, groups = group_count, outcomes,
                     estimate = s$estimate, lower = interval[1], upper = interval[2]),
          file.path(dest, "decision.csv"), row.names = FALSE)
snapshot <- file.path(dest, "summary.rds")
saveRDS(s, snapshot)
template <- readLines("report.qmd")
writeLines(sub("__SUMMARY_SHA256__", unname(file_hashes(snapshot)), template, fixed = TRUE),
           file.path(dest, "report.qmd"))
cat("\nAggregate report ready in", dest, "\n")
