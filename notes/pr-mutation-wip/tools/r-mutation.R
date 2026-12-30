# Diff-scoped mutation testing of a package's R code with mutator: at most
# one mutant per changed line, arid code skipped, chosen before any test runs.
#
# Environment:
#   PKG            package directory (default ".")
#   BASE           commit the changes are taken since (the merge base); or
#   CHANGES_TSV    a file of "path<TAB>line" rows, path relative to PKG (tests)
#   OUT            where the JSON of the selected mutants goes
#   OPERATORS      mutator operator ids or families, one per line (default set)
#   PRIORITY       operator ids, best first, one per line: the per-line choice
#   ARID_CALLS     calls whose whole extent is arid (logging), one regex per line
#   MESSAGE_CALLS  calls whose message text is arid (conditions), one per line
#   TEXT_CALLS     calls that build text inside a message call, one per line
#   EXCLUDE        regexes for R/ paths never mutated, one per line
#   PER_LINE       mutants per changed line (default 1)
#   MAX_MUTANTS    cap on the mutants run, best first (default 50)
#   CORES          parallel workers (default: detected)
#   TIMEOUT        seconds per mutant; empty lets mutator calibrate
#   DRY_RUN        "true": select and write OUT, run no test
lines_of <- function(name, default = character()) {
  v <- Sys.getenv(name, "")
  if (!nzchar(trimws(v))) return(default)
  v <- trimws(strsplit(v, "\n", fixed = TRUE)[[1]])
  v[nzchar(v) & !startsWith(v, "#")]
}
num_of <- function(name, default) {
  v <- suppressWarnings(as.numeric(Sys.getenv(name, "")))
  if (is.na(v)) default else v
}

pkg <- normalizePath(Sys.getenv("PKG", "."), mustWork = TRUE)
out <- Sys.getenv("OUT", "r-mutants.json")
operators <- lines_of("OPERATORS", "default")
priority <- lines_of("PRIORITY", c(
  "rel_boundary", "cond_negate", "logic_swap", "named_arg_drop", "return_null",
  "not_remove", "and_or_operand", "rel_swap", "bool_flip", "fun_swap",
  "arith_swap", "error_handling", "loop_ctrl", "super_assign", "arith_extra",
  "stmt_delete", "na_replace", "const_null"))
arid_calls <- lines_of("ARID_CALLS", c(
  "message", "packageStartupMessage", "cli::cli_inform", "cli::cli_alert.*",
  "cli::cli_text", "cli::cli_h[1-3]", "cli::cli_bullets", "cli::cli_progress_.*",
  "cli::cli_rule", "cli::cli_verbatim", "cli::cli_code", "cli::cli_li",
  "cli::cli_ul", "cli::cli_ol", "cli::cli_dl", "cli::cli_par", "cli::cli_div",
  "cli::cli_end", "cli::cli_blockquote", "rlang::inform"))
message_calls <- lines_of("MESSAGE_CALLS", c(
  "stop", "warning", "rlang::abort", "rlang::warn", "cli::cli_abort",
  "cli::cli_warn", "simpleError", "simpleWarning", "simpleCondition",
  "simpleMessage", "errorCondition", "warningCondition", "stopifnot"))
text_calls <- lines_of("TEXT_CALLS", c(
  "paste", "paste0", "sprintf", "gettext", "gettextf", "ngettext", "format",
  "formatC", "prettyNum", "sQuote", "dQuote", "shQuote", "toString",
  "encodeString", "trimws", "c", "glue::glue", "cli::format_inline",
  "cli::pluralize"))
exclude <- lines_of("EXCLUDE", c(
  "^R/RcppExports\\.R$", "^R/cpp11\\.R$", "^R/import-standalone-.*\\.R$",
  "^R/.*[-_]generated\\.R$"))
per_line <- as.integer(num_of("PER_LINE", 1))
max_mutants <- as.integer(num_of("MAX_MUTANTS", 50))
dry_run <- identical(tolower(Sys.getenv("DRY_RUN", "")), "true")

# --- the changed lines -------------------------------------------------------

rel_path <- function(p) {
  p <- normalizePath(p, mustWork = FALSE)
  prefix <- paste0(pkg, "/")
  ifelse(startsWith(p, prefix), substring(p, nchar(prefix) + 1L), p)
}

changed <- if (nzchar(Sys.getenv("CHANGES_TSV"))) {
  t <- utils::read.delim(Sys.getenv("CHANGES_TSV"), header = FALSE,
    col.names = c("file", "line"), colClasses = c("character", "integer"))
  data.frame(file = t$file, line = t$line, stringsAsFactors = FALSE)
} else {
  base <- Sys.getenv("BASE")
  if (!nzchar(base)) stop("BASE or CHANGES_TSV must be set", call. = FALSE)
  ch <- mutator::git_changes(from = base, dir = pkg)
  ch <- ch[!ch$deleted, , drop = FALSE]
  rows <- Map(function(f, s, e) data.frame(file = rel_path(f), line = seq.int(s, e)),
    ch$file, ch$start, ch$end)
  do.call(rbind, c(list(data.frame(file = character(), line = integer())), rows))
}
changed <- changed[grepl("^R/[^/]+\\.[Rr]$", changed$file), , drop = FALSE]
skip <- Reduce(`|`, lapply(exclude, grepl, x = changed$file), FALSE)
if (any(skip)) {
  message(sprintf("Excluded: %s", paste(unique(changed$file[skip]), collapse = ", ")))
  changed <- changed[!skip, , drop = FALSE]
}
changed <- unique(changed)

write_out <- function(mutants, extra = list()) {
  jsonlite::write_json(c(list(tool = "mutator",
    version = as.character(utils::packageVersion("mutator")),
    mutants = mutants), extra), out, auto_unbox = TRUE, pretty = TRUE, null = "null")
}

if (nrow(changed) == 0L) {
  message("No changed lines in R/: nothing to mutate.")
  write_out(list(), list(changed_lines = 0L, candidates = 0L))
  quit(save = "no", status = 0)
}
message(sprintf("%d changed line(s) in %d R file(s).", nrow(changed),
  length(unique(changed$file))))

# --- where a mutant is, exactly ----------------------------------------------
#
# mutator places an operator mutant at its enclosing statement, or at its whole
# function, because R keeps no source reference below a statement. Walking the
# mutant's AST beside the original's finds the node it changed; the parse data
# of the original then gives that node's line and text. The same walk answers
# whether the node sits in logging or in a message.

deparse1l <- function(x) paste(trimws(deparse(x, width.cutoff = 500L)), collapse = " ")
same <- function(a, b) identical(deparse(a), deparse(b))

# Path of indices to the node `m` changed in `o`. A call that lost an element
# (a deleted statement, a dropped argument) ends the path at that element.
diff_path <- function(o, m) {
  if (is.call(o) && is.call(m)) {
    if (length(o) == length(m)) {
      for (i in seq_along(o)) {
        if (!same(o[[i]], m[[i]])) {
          rest <- diff_path(o[[i]], m[[i]])
          return(structure(c(i, rest), deleted = isTRUE(attr(rest, "deleted"))))
        }
      }
      return(integer())
    }
    if (length(o) == length(m) + 1L) {
      for (i in seq_along(o)) {
        if (i > length(m) || !same(o[[i]], m[[i]])) {
          rest <- as.list(o)[-i]
          if (all(mapply(same, rest, as.list(m)))) return(structure(i, deleted = TRUE))
          break
        }
      }
    }
  }
  integer()
}

call_name <- function(x) {
  if (!is.call(x)) return(NA_character_)
  h <- x[[1]]
  if (is.symbol(h)) return(as.character(h))
  if (is.call(h) && length(h) == 3L && as.character(h[[1]]) %in% c("::", ":::")) {
    return(paste0(as.character(h[[2]]), "::", as.character(h[[3]])))
  }
  NA_character_
}
matches_any <- function(name, patterns) {
  if (is.na(name)) return(FALSE)
  bare <- sub("^.*::", "", name)
  any(vapply(patterns, function(p) {
    p <- paste0("^(", p, ")$")
    grepl(p, name) || (!grepl("::", p, fixed = TRUE) && grepl(p, bare)) ||
      grepl(p, paste0(sub("::.*$", "", p), bare))
  }, logical(1)))
}

# Arid: the node is in (or is) a logging call, or it changes only the text of a
# message: a string, the call. flag, or anything built by a text call, inside
# the arguments of a condition call.
arid_reason <- function(top, path) {
  node <- top
  for (k in seq_along(path)) {
    nm <- call_name(node)
    if (matches_any(nm, arid_calls)) return(paste0("inside ", nm, "()"))
    if (matches_any(nm, message_calls) && k <= length(path)) {
      i <- path[[k]]
      if (i == 1L) return(NA_character_)
      argname <- names(node)[i]
      if (!is.null(argname) && argname %in% c("call.", "call", ".call", "domain",
        "appendLF", "immediate.", "noBreaks.", ".envir", ".frame")) {
        return(paste0("message text of ", nm, "()"))
      }
      sub <- node[[i]]
      rest <- path[-seq_len(k)]
      if (is.character(sub) && length(rest) == 0L) return(paste0("message text of ", nm, "()"))
      ok <- TRUE
      cur <- sub
      for (j in seq_along(rest)) {
        if (!matches_any(call_name(cur), text_calls)) { ok <- FALSE; break }
        cur <- cur[[rest[[j]]]]
      }
      if (ok && (length(rest) > 0L || is.character(sub))) {
        return(paste0("message text of ", nm, "()"))
      }
      return(NA_character_)
    }
    if (!is.call(node) || path[[k]] > length(node)) break
    node <- node[[path[[k]]]]
  }
  nm <- call_name(node)
  if (matches_any(nm, arid_calls)) return(paste0("inside ", nm, "()"))
  NA_character_
}

# Parse data of one file: the children of a node, in source order.
file_info <- local({
  cache <- new.env()
  function(path) {
    if (!is.null(cache[[path]])) return(cache[[path]])
    parsed <- parse(path, keep.source = TRUE)
    pd <- utils::getParseData(parsed, includeText = TRUE)
    pd <- pd[pd$token != "COMMENT", , drop = FALSE]
    pd <- pd[order(pd$line1, pd$col1, -pd$line2, -pd$col2), , drop = FALSE]
    kids <- split(pd$id, pd$parent)
    tops <- pd$id[pd$parent == 0L]
    info <- list(
      plain = parse(path, keep.source = FALSE),
      pd = pd, rows = setNames(seq_len(nrow(pd)), pd$id), kids = kids, tops = tops,
      src = readLines(path, warn = FALSE))
    cache[[path]] <- info
    info
  }
})

pd_row <- function(fi, id) fi$pd[fi$rows[[as.character(id)]], ]
pd_kids <- function(fi, id) {
  k <- fi$kids[[as.character(id)]]
  if (is.null(k)) return(fi$pd[0, ])
  fi$pd[fi$rows[as.character(k)], ]
}
is_operand <- function(tok) tok %in% c("expr", "equal_assign", "expr_or_assign_or_help",
  "SYMBOL", "STR_CONST", "NUM_CONST", "NULL_CONST", "SYMBOL_FUNCTION_CALL")

# The parse node of AST child `i` of `ast`, whose parse node is `id`. NA when
# the shape is not one this knows; the caller then stays at `id`.
child_node <- function(fi, id, ast, i) {
  kids <- pd_kids(fi, id)
  tok <- kids$token
  if (nrow(kids) == 1L && tok == "expr") return(child_node(fi, kids$id, ast, i))
  head <- if (nrow(kids)) tok[1] else ""
  ops <- which(!is_operand(tok) & !tok %in% c("'('", "')'", "'{'", "'}'", "','",
    "'['", "']'", "LBB", "EQ_SUB", "SYMBOL_SUB", "EQ_FORMALS", "SYMBOL_FORMALS"))
  operands <- kids$id[is_operand(tok)]
  call_args <- function(open, close) {
    # Arguments between the brackets, split at commas; the operand of each.
    lo <- which(tok == open)[1]; hi <- max(which(tok == close))
    segs <- list(); cur <- integer()
    if (!is.na(lo) && hi > lo + 1L) for (j in (lo + 1L):(hi - 1L)) {
      if (tok[j] == "','") { segs[[length(segs) + 1L]] <- cur; cur <- integer() }
      else cur <- c(cur, j)
    }
    if (!is.na(lo) && hi > lo + 1L) segs[[length(segs) + 1L]] <- cur
    vapply(segs, function(s) {
      e <- s[is_operand(tok[s])]
      if (length(e)) kids$id[e[length(e)]] else if (length(s)) kids$id[s[1]] else NA_integer_
    }, integer(1))
  }
  fn <- if (is.call(ast)) call_name(ast) else NA_character_
  if (head == "IF" || head == "WHILE") {
    if (i == 1L) return(kids$id[1])
    return(operands[i - 1L])
  }
  if (head == "FOR") {
    if (i == 1L) return(kids$id[1])
    fc <- pd_kids(fi, kids$id[tok == "forcond"])
    if (i == 2L) return(fc$id[fc$token == "SYMBOL"][1])
    if (i == 3L) return(fc$id[fc$token == "expr"][1])
    return(operands[length(operands)])
  }
  if (head == "REPEAT") return(if (i == 1L) kids$id[1] else operands[1])
  if (head %in% c("FUNCTION", "'\\\\'")) return(if (i == 3L) operands[length(operands)] else kids$id[1])
  if (head == "'{'") return(if (i == 1L) kids$id[1] else operands[i - 1L])
  if (head == "'('" && identical(fn, "(")) return(if (i == 1L) kids$id[1] else operands[1])
  if (length(tok) >= 2L && tok[2] == "'('" && is_operand(tok[1])) {
    if (i == 1L) return(kids$id[1])
    return(call_args("'('", "')'")[i - 1L])
  }
  if (length(tok) >= 2L && tok[2] %in% c("'['", "LBB")) {
    if (i == 1L) return(kids$id[2])
    if (i == 2L) return(kids$id[1])
    return(call_args(tok[2], "']'")[i - 2L])
  }
  if (length(ops) == 1L) {
    if (i == 1L) return(kids$id[ops])
    if (tok[ops] == "RIGHT_ASSIGN") operands <- rev(operands)
    if (tok[ops] == "PIPE") return(NA_integer_)
    return(operands[i - 1L])
  }
  NA_integer_
}

locate <- function(src, mutant_file) {
  fi <- file_info(src)
  m <- tryCatch(parse(mutant_file, keep.source = FALSE), error = function(e) NULL)
  # mutator writes a mutant without the top-level constants (a roxygen NULL,
  # "_PACKAGE"), so only the calls line up.
  lang <- which(vapply(fi$plain, is.language, logical(1)))
  if (is.null(m) || length(m) != length(lang)) return(NULL)
  j <- which(!mapply(same, as.list(fi$plain)[lang], as.list(m)))
  if (length(j) != 1L) return(NULL)
  k <- lang[j]
  o <- fi$plain[[k]]
  path <- diff_path(o, m[[j]])
  deleted <- isTRUE(attr(path, "deleted"))
  ids <- fi$tops[k]
  ast <- o
  for (i in path) {
    nxt <- tryCatch(child_node(fi, ids[length(ids)], ast, i), error = function(e) NA_integer_)
    if (length(nxt) != 1L || is.na(nxt)) break
    ids <- c(ids, nxt)
    ast <- if (is.call(ast) && i <= length(ast)) ast[[i]] else ast
  }
  row <- pd_row(fi, ids[length(ids)])
  precise <- length(ids) == length(path) + 1L
  # A changed operator or function name reads better with its operands:
  # `x > 1` -> `x >= 1`, not `>` -> `>=`.
  head_only <- precise && length(path) > 0L && path[[length(path)]] == 1L && !deleted
  shown <- if (head_only) ids[length(ids) - 1L] else ids[length(ids)]
  spath <- if (head_only) path[-length(path)] else path
  text <- gsub("[[:space:]]+", " ", utils::getParseText(fi$pd, shown))
  mnode <- m[[j]]
  ok <- TRUE
  for (i in spath) {
    if (is.call(mnode) && i <= length(mnode)) mnode <- mnode[[i]] else { ok <- FALSE; break }
  }
  replacement <- if (deleted) "" else if (ok) deparse1l(mnode) else NA_character_
  line <- if (precise || row$line1 == row$line2) row$line1 else NA_integer_
  list(line = line, end_line = row$line2, col = row$col1,
    original = text, replacement = replacement, deleted = deleted,
    arid = arid_reason(o, as.integer(path)))
}

# --- choose the mutants ------------------------------------------------------

choose <- function(specs) {
  rows <- lapply(names(specs), function(id) {
    s <- specs[[id]]
    loc <- tryCatch(locate(s$src, s$mutant_file), error = function(e) NULL)
    op <- s$loc$operator_id
    if (is.null(loc)) {
      exact <- isTRUE(s$loc$start_line == s$loc$end_line)
      loc <- list(line = if (exact) s$loc$start_line else NA_integer_,
        end_line = s$loc$end_line, col = NA_integer_,
        original = NA_character_, replacement = NA_character_, deleted = FALSE,
        arid = NA_character_)
    }
    data.frame(id = id, file = rel_path(s$src), op = if (is.null(op)) NA_character_ else op,
      line = loc$line, end_line = loc$end_line, col = loc$col,
      original = loc$original, replacement = loc$replacement, deleted = loc$deleted,
      arid = loc$arid, stringsAsFactors = FALSE)
  })
  cand <- do.call(rbind, rows)
  key <- paste(changed$file, changed$line)
  cand$on_change <- paste(cand$file, cand$line) %in% key
  cand$rank <- match(cand$op, priority)
  n_all <- nrow(cand)
  arid <- cand[cand$on_change & !is.na(cand$arid), , drop = FALSE]
  keep <- cand[cand$on_change & is.na(cand$arid) & !is.na(cand$rank), , drop = FALSE]
  keep <- keep[order(keep$file, keep$line, keep$rank, keep$col, keep$id), , drop = FALSE]
  keep <- keep[stats::ave(seq_len(nrow(keep)), keep$file, keep$line, FUN = seq_along) <= per_line, , drop = FALSE]
  capped <- 0L
  if (nrow(keep) > max_mutants) {
    capped <- nrow(keep) - max_mutants
    keep <- keep[order(keep$rank, keep$file, keep$line), , drop = FALSE][seq_len(max_mutants), ]
  }
  selection <<- list(all = n_all, off_change = sum(!cand$on_change), arid = arid,
    chosen = keep, capped = capped,
    lines_without = setdiff(key, paste(cand$file[cand$on_change], cand$line[cand$on_change])))
  message(sprintf(
    "Selected %d mutant(s) from %d: %d off the changed lines, %d arid, %d past the cap.",
    nrow(keep), n_all, sum(!cand$on_change), nrow(arid), capped))
  specs[keep$id]
}

# --- run mutator, choosing before any test runs ------------------------------
#
# mutator has no hook for choosing mutants, so three of its internal functions
# are wrapped, for the commit this workflow pins: collect_mutant_specs (which
# names the files it could not mutate), sample_mutant_specs (the choice above
# replaces its sample) and build_mutant_test_plan (which says which mutants no
# test covers).

selection <- NULL
uncovered <- character()
ns <- asNamespace("mutator")
internal <- function(name, args) {
  f <- get0(name, envir = ns, inherits = FALSE)
  if (!is.function(f) || !all(args %in% names(formals(f)))) {
    stop(sprintf("mutator %s has no %s(%s): pin the commit this workflow names",
      utils::packageVersion("mutator"), name, paste(args, collapse = ", ")), call. = FALSE)
  }
  f
}
collect_specs <- internal("collect_mutant_specs", c("r_files", "mutation_dir"))
sample_specs <- internal("sample_mutant_specs", c("specs", "max_mutants"))
test_plan <- internal("build_mutant_test_plan", c("mutants", "coverage_guided"))

# mutator keeps a mutant only if deparse() of it parses again. When the
# engine's parse raises an error instead, it drops every mutant of the file
# and says so only in a message: deparse() writes a bidi control character
# such as "\u202a" as itself in a UTF-8 locale, and R's parser refuses it
# (zumsgpack's R/classes.R, 0 mutants of 697). The summary names such files.
unmutated <- list()
collect_c <- function(...) {
  pending <- NULL
  withCallingHandlers(collect_specs(...), message = function(m) {
    txt <- conditionMessage(m)
    if (startsWith(txt, "C_mutate_file error: ")) {
      pending <<- trimws(sub("^C_mutate_file error: ", "", txt))
    } else if (!is.null(pending) && grepl("^Generated 0 AST-based mutants for ", txt)) {
      f <- trimws(sub("^Generated 0 AST-based mutants for ", "", txt))
      unmutated[[f]] <<- pending
      pending <<- NULL
    }
  })
}
utils::assignInNamespace("collect_mutant_specs", collect_c, ns = "mutator")
utils::assignInNamespace("sample_mutant_specs", function(specs, ...) {
  sample_specs(choose(specs), ...)
}, ns = "mutator")
utils::assignInNamespace("build_mutant_test_plan", function(...) {
  plan <- test_plan(...)
  uncovered <<- names(plan)[vapply(plan, function(p) identical(p$action, "survived"), logical(1))]
  plan
}, ns = "mutator")

changes <- data.frame(file = file.path(pkg, changed$file), start = changed$line,
  end = changed$line, stringsAsFactors = FALSE)
cores <- as.integer(num_of("CORES", max(1L, parallel::detectCores())))
timeout <- num_of("TIMEOUT", NA)
started <- Sys.time()
res <- if (dry_run) {
  # The choice alone, without the baseline run: what the tests check.
  files <- file.path(pkg, unique(changed$file))
  specs <- collect_c(files, file.path(tempdir(), "mutants"), 0L, operators, changes, "lines")
  choose(specs)
  NULL
} else tryCatch(
  mutator::mutate_package(pkg, cores = cores, changes = changes,
    operators = operators, max_show = 0L,
    timeout_seconds = if (is.na(timeout) || timeout <= 0) NULL else timeout,
    mutation_dir = file.path(tempdir(), "mutants")),
  error = function(e) e)
elapsed <- as.numeric(Sys.time() - started, units = "secs")

failed <- inherits(res, "error")
if (failed) message("mutator failed: ", conditionMessage(res))
status_of <- function(id) {
  if (is.null(res) || failed || is.null(res$package_mutants[[id]])) return("not-run")
  st <- tolower(res$package_mutants[[id]]$status)
  if (identical(st, "hang")) "timeout" else st
}
mutants <- if (is.null(selection)) list() else lapply(seq_len(nrow(selection$chosen)), function(i) {
  r <- selection$chosen[i, ]
  list(file = r$file, line = r$line, end_line = r$end_line, col = r$col,
    operator = r$op, original = r$original, replacement = r$replacement,
    deleted = r$deleted, status = status_of(r$id), covered = !(r$id %in% uncovered),
    source = trimws(file_info(file.path(pkg, r$file))$src[r$line]))
})
write_out(mutants, list(
  changed_lines = nrow(changed),
  candidates = if (is.null(selection)) 0L else selection$all,
  arid = if (is.null(selection)) list() else lapply(seq_len(nrow(selection$arid)), function(i) {
    r <- selection$arid[i, ]
    list(file = r$file, line = r$line, operator = r$op, reason = r$arid)
  }),
  capped = if (is.null(selection)) 0L else selection$capped,
  unmutated = lapply(names(unmutated), function(f) list(file = file.path("R", f), error = unmutated[[f]])),
  seconds = round(elapsed),
  error = if (failed) conditionMessage(res) else NULL))
s <- vapply(mutants, `[[`, "", "status")
message(sprintf("%d mutant(s): %d killed, %d survived, %d other, in %.0f s.",
  length(s), sum(s == "killed"), sum(s == "survived"), sum(!s %in% c("killed", "survived")), elapsed))
