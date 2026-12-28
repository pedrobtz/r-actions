# r-mutation.yml self-test: f-base.R is the merge base, this the pull request.
clamp <- function(x, hi) {
  if (x > hi) {
    message("clamped to ", hi)
    return(hi)
  }
  x
}

check <- function(x) {
  if (!is.numeric(x)) stop("`x` must be numeric, not ", class(x)[1], call. = FALSE)
  x * 2
}
