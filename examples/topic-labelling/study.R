# The same ordered files identify a completed study for both readers.
study_files <- function(controls) {
  c("protocol.rds", "cases.csv", "current-model.rds", "current-attempts.rds",
    "challenger-model.rds", "challenger-attempts.rds",
    if (controls) "development-controls.rds")
}

file_hashes <- function(paths) {
  hashes <- tools::sha256sum(paths)
  if (anyNA(hashes)) stop("Unable to read a study file.")
  hashes
}

study_digest <- function(run, controls) {
  hashes <- file_hashes(file.path(run, study_files(controls)))
  tools::sha256sum(bytes = charToRaw(paste(hashes, collapse = "\n")))
}

read_study <- function(run) {
  status <- readLines(file.path(run, "STATUS"))
  if (length(status) != 2L || status[1] != "complete")
    stop("Expected a complete study with checksums. For older studies use the original scripts.")
  controls <- file.exists(file.path(run, "development-controls.rds"))
  if (!identical(status[2], study_digest(run, controls)))
    stop("Study files changed after inference.")
  protocol <- readRDS(file.path(run, "protocol.rds"))
  if (!identical(unname(file_hashes(file.path(run, "cases.csv"))), protocol$cases_sha256))
    stop("Case table differs from the frozen run.")
  cases <- read.csv(file.path(run, "cases.csv"), colClasses = "character", na.strings = character())
  stopifnot(identical(names(protocol$prompts), cases$case_id),
            identical(controls, any(cases$split == "development")))
  list(id = paste0("run_", status[2]), protocol = protocol, cases = cases)
}
