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

write_page <- function(out, assets, name, blocks, styles = "style.css") {
  if (file.exists(out)) stop("Choose a new file.")
  read_asset <- function(file) readLines(file.path(assets, file), encoding = "UTF-8")
  scripts <- c(read_asset("page.js"), "", read_asset(paste0(name, ".js")))
  parts <- list("@@STYLE@@" = unlist(lapply(styles, read_asset)), "@@DATA@@" = unlist(blocks),
                "@@SCRIPT@@" = scripts)
  template <- read_asset(paste0(name, ".html"))
  stopifnot(all(vapply(names(parts), function(k) sum(template == k) == 1L, logical(1))))
  lines <- unlist(lapply(template, function(line) if (line %in% names(parts)) parts[[line]] else line))
  writeLines(lines, out, useBytes = TRUE)
}
