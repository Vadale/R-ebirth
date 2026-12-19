# Ubuntu R release. Stock R, no relm installation or model files.
source("examples/experiment-replay/build.R")
reject <- function(expr, expected) {
  result <- tryCatch(force(expr), error = identity)
  stopifnot(inherits(result, "error"), grepl(expected, conditionMessage(result), fixed = TRUE))
}

study <- read_recording()
stopifnot(length(study) == 2L)
for (name in c("direct", "explicit")) {
  x <- study[[name]]
  direct <- name == "direct"
  stopifnot(x$first == if (direct) 4L else 7L,
            x$source == if (direct) 20L else 32L,
            x$original$id[x$first] == if (direct) 14L else 331L,
            x$addition$id[x$first] == if (direct) 199L else 305L,
            identical(x$zero$id, x$original$id), all(x$zero$coef == 0),
            all(x$addition$coef == 1), all(is.na(x$original$coef)),
            nrow(x$residual) == 896, x$residual$neuron[1] == 495L,
            all(diff(abs(x$residual$difference)) <= 0))
}
stopifnot(isTRUE(all.equal(study$direct$residual$difference[1], -0.138950526714325)),
          anyNA(study$explicit$prob$reference), anyNA(study$explicit$prob$intervention),
          study$direct$addition$piece[4] == "\n")
stopifnot(is.na(divergence(1:4, 1:4)), divergence(c(3L, 4L, 5L), c(3L, 1L, 5L)) == 2L)
reject(divergence(1:2, 1:3), "unpaired")
run <- readRDS(file.path(recorded, "all-results.rds"))[["direct-addition"]]
run$timeline$source_pos[2L] <- run$timeline$source_pos[1L]
reject(timeline(run, 1), "source_pos")

# A modified recording must fail before any RDS is decoded.
copy <- tempfile()
dir.create(copy)
files <- c("SHA256SUMS", inputs)
stopifnot(file.copy(file.path(recorded, files), copy))
writeLines("unreadable", file.path(copy, "all-results.rds"))
reject(read_recording(copy), "digest")
writeLines("changed", file.path(copy, "SHA256SUMS"))
reject(read_recording(copy), "manifest")

encoded <- table_block("unsafe", data.frame(value = "</script>%3C\n"))
stopifnot(encoded[3L] == "%3C%2Fscript%3E%253C%0A")
out <- tempfile(fileext = ".html")
build(out)
html <- paste(readLines(out), collapse = "\n")
stopifnot(grepl("New", html, fixed = TRUE), grepl("default-src 'none'", html, fixed = TRUE),
          !grepl("/Users/|/home/|%2FUsers%2F|%2Fhome%2F|https?://|<script[^>]+src=|@@", html),
          !("relm" %in% loadedNamespaces()))
reject(build(out), "new file")
cat("Offline experiment replay checks passed.\n")
