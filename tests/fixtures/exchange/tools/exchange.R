# See exchange.yml: `write DIR` leaves this leg's files there, `check DIR...`
# reads every leg's.
args <- commandArgs(trailingOnly = TRUE)
value <- list(int = c(1L, NA), dbl = c(0.1, NaN, -0), chr = c("caf\u00e9", NA))

if (args[[1L]] == "write") {
  exchangefixture::put(value, file.path(args[[2L]], "value.rds"))
  writeLines(R.version.string, file.path(args[[2L]], "platform.txt"))
} else {
  for (dir in args[-1L]) {
    cat(dir, ":", readLines(file.path(dir, "platform.txt")), "\n")
    stopifnot(identical(exchangefixture::get(file.path(dir, "value.rds")), value))
  }
}
