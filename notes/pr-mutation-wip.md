# Changed-lines mutation testing on pull requests: work in progress

Paused on 28 December 2026. This file holds the state so that the work can
resume without the scratch directory it was done in. Delete `notes/` before
merging the pull request (r-actions#175).

## Goal

Google-style diff-based mutation testing on pull requests, for C (Mull) and R
(mutator). Only the changed lines are mutated, with at most one mutant shown
per line and arid code skipped. Each survivor is posted as a review comment on
its line. Nothing is gated. The weekly whole-package `mutation.yml` run is
unchanged.

## State

| Item | State |
| :--- | :---- |
| r-actions branch `mutation-pr` | pushed; draft PR r-actions#175 |
| `mutation.yml` `changed-lines-only`, `arid`, `priority`, output `mutants` | done, piloted |
| `r-mutation.yml` (new) | done, piloted |
| `mutation-review.yml` (new, `pull-requests: write`) | done, piloted |
| `tests/check-mutation-pr.sh` + two self-test jobs | done; green in CI (run 52253586910) |
| README sections, `examples/mutation-pr.yml` | done |
| zizmor, `tests/lint-workflows.py` | clean at 351bd8d |
| Pilot on zumsgpack | runs 1 to 3 done; run 4 (keep path) not done |
| Merge, release v1.58.0 | not done |
| zumsgpack issue for the new survivors | not filed (list below) |

`main` moved twice while this was open: #174 (gate change, already rebased in)
and #176 (merged 08:18 UTC, not yet rebased in). Rebase, rerun
`tools/build-workflows.py` from the repository root (it copies the `changes`
job from `mutation.yml` into `r-mutation.yml`), then lint and test.

## The R tool: mutator, not muttest

Both were checked in their source, not their READMEs.

- **mutator** (PRL-PRG). HEAD `cace5df3ab6e6499b62b59bd190d2e469e26a665`
  (0.4.0.9000, 2026-12-28). Tag v0.4.0 is `b900cc0`. CRAN has 0.3.1, which
  has no diff mode.
  - Diff mode: `changes =`, `git_changes()` and `diff_changes()` in
    `R/changes.R`, since 0.4.0. `changes_scope` is `lines` or `functions`.
  - 31 operators, 19 of them on by default, with `operators =` to pick
    them.
  - Coverage-guided test selection per test block (the `per_test` backend),
    fail-fast, and timeouts calibrated from the clean run.
  - testthat 3 in process. Compiled code is compiled once and `src/` is
    symlinked into the mutant copies.
  - There is no per-line limit and no hook for one. The driver wraps three
    internals with `assignInNamespace`: `collect_mutant_specs`,
    `sample_mutant_specs` and `build_mutant_test_plan`. They exist in both
    v0.4.0 and HEAD, and the driver checks their formals.
  - A mutant's location is its enclosing top-level expression. imputesrcref
    (`6fb4435f3393c71da676956d126d2bc8f8e256c0`) refines it only partly. The
    driver finds the exact node by diffing the parse trees.
- **muttest** 0.3.0 has no diff mode, only subsetting the plan by hand. It
  has no default operator set. Its timeout counts from queueing
  (jakubsob/muttest#15, open). Its strong points are exact treesitter
  locations and Stryker JSON output.

### Evidence on zumsgpack at 0020ee6

All runs were local, on a Mac with four workers and one mutant per line.

| Change set | Changed lines | Mutants run | Survived | Wall seconds | Baseline | Execution |
| :--------- | ------------: | ----------: | -------: | -----------: | -------: | --------: |
| PR 12's lines | 40 | 15 | 5 | 185 | 76 | 21 |
| PR 7's lines | 55 | 12 | 5 | 231 | 75 | 56 |
| zumsgpack#103's 7 lines | 7 | 4 | 4 | 221 (rerun: 209) | 81 (74) | 49 (46) |
| muttest, all of `R/` | | 465 | 70 | about 5,000 | | |

- zumsgpack#103 lists seven known gaps. Three of them are in `R/classes.R`,
  which mutator cannot mutate (see "Limitations").
- One mutant per line found gaps 2, 5 and 6.
- On gap 7's line it found a gap #103 does not list: `limit <= 0` to
  `limit < 0` survives (read.R:148).
- Every mutant on those lines (49 of them, 372 s) found gaps 2, 5, 6 and 7.
- The rerun with the final driver (`runs/i103b.json`) shows all four as
  covered. An early run labelled them uncovered because of a driver bug,
  since fixed.

## Pilot (zumsgpack)

The base branch, `mutation-pilot-base` (ddb3acf), is main plus a
`mutation-pr.yaml` caller at `@mutation-pr`, with the other workflows removed
so the pilot used no other runners. PR #104 (`mutation-pilot-change`) adds
`zmp_status_is_limit()` in C and `zmp_limit_is_small()` in R, both tested away
from their boundaries.

| Run | Head | What | C job | R job | Result |
| :-- | :--- | :--- | :---- | :---- | :----- |
| 52251952913 | e3e88f9 | first push | 7m17s (apt 7m07s, 259 kB/s) | 3m11s (mutate 85 s) | 2 comments, on the right lines |
| 52253622720 | e81b590 | boundary tests added | 23 s | 2m57s (mutate 101 s) | both killed; both comments deleted |
| 52254774928 | d4c713a | R test at 1000 removed again | 38 s | 2m44s | 1 new comment (5071756155, R/args.R:114) |

Run 1 posted review 6527563855, with an empty body, which GitHub accepted. It
had two comments:

- 5071644106 on `R/args.R:114`: "`x <= 1000` → `x < 1000` survived: no test
  failed. A test at the boundary would catch it."
- 5071644111 on `src/zmp_status.c:41`: "`return i >= 7 && i <= 10;` →
  `return i > 7 && i <= 10;` survived: …"

Mull's `gitDiffRef` with a depth-1 fetch of the merge base mutated only line
41: four mutants, run in under a second. Deleting `stop()` on line 112 was
chosen and killed, so it was not treated as arid. Seven arid mutants (the
`stop()` message text and `call. = FALSE`) were skipped.

In run 2, once both comments were deleted, review 6527563855 disappeared from
the reviews list. Replaying `review.py` locally on run 2's exact `RESULTS`
gives "Earlier survivors: 2 now killed, 0 still survive" and a table of both.
The job summary is now also printed to the log (351bd8d), because the API
serves logs but not summaries.

PR #105 (`mutation-pilot-docs`) is a Markdown-only change:

- With `ci:docs`, runs 52253656047 and 52253657773 skipped every job and
  started no runner.
- With the label removed, run 52253759677 ran only the two gate jobs (4 s and
  8 s); the mutation and review jobs were skipped.

Every run ended green.

### Still to do in the pilot

1. Run 4: push a commit that changes nothing in `R/args.R`. Check that
   comment 5071756155 is kept (`line` still set by GitHub), that no review is
   posted, and that the summary in the log says "1 still survive".
2. Check whether `R/classes.R` mutates on Linux (C.UTF-8). On macOS it gets 0
   mutants (see "Limitations").
3. Close #104 and #105 without merging, and delete `mutation-pilot-base`,
   `mutation-pilot-change` and `mutation-pilot-docs`.

## Permissions

The mutation jobs keep `contents: read` and run the package's code.
`mutation-review.yml` alone asks for `pull-requests: write`. Review comments
need that scope, and the review job checks nothing out and runs none of the
package's code. It is a separate workflow because a reusable workflow cannot
be granted more than its caller holds, the `report.yml` precedent.

A pull request from a fork gets a read-only token. Its run writes the job
summary only (`CAN_WRITE` is false).

## Limitations found

- **Bidi characters.** mutator drops every mutant of a file whose mutants do
  not parse back. In a UTF-8 locale, `deparse("\u202a")` emits the raw bidi
  character and R's parser refuses it. zumsgpack's `R/classes.R` gets 0
  mutants for this reason, and the summary names such files. Running under
  the C locale is lossy (`<U+202A>`) and caused false kills, so it was
  reverted. This is upstream; nothing was filed without asking.
- **Mull operators.** Mull 0.35.0 has no `&&`/`||` mutator. `cxx_logical`
  holds only `remove_negation`.
- **Install time.** The C job's time is dominated by apt installing clang-18
  and llvm-18: 7 minutes on a slow mirror, 20 s on a good one.
- **Pinned mutator.** mutator is pinned by commit because the driver wraps
  its internals.

## Survivors to file on zumsgpack (not yet filed)

These are from mutator at 0020ee6 (`runs/pr12-run.json`, `runs/pr7-run.json`,
`runs/i103b.json`). Each is covered and survived its covering tests.

1. read.R:148: `limit <= 0` to `limit < 0`. `options(timeout = 0)` is never
   tested.
2. zu_source.R:91: deleting `for (w in why) warning(w, call. = FALSE)`. The
   warnings of a successful open are never checked to be re-raised.
3. zu_source.R:77: `why <<-` to `why <-` in the warning handler. Nothing
   checks that a failed open's message names the warning's cause.
4. annotate.R:35: deleting `zmp_arg_flag(sequence, ...)`. No test passes an
   invalid `sequence`.
5. decode.R:265: deleting `zmp_arg_flag(data_frame, ...)`. No test passes an
   invalid `data_frame`.
6. annotate.R:58: `max(nchar(a$hex))` to `min(...)`. Hex column alignment
   with mixed widths is not compared.
7. annotate.R:67: deleting `invisible(x)` in `print.msgpack_annotation`. The
   print method's return value is not checked.

These are not gaps: zu_source.R:92 deleting `invisible(x)` (the caller
ignores the result), and zu_source.R:87 `silent = TRUE` flipped (printing
only).

## Files

- `tools/`: the scratch sources that `build-workflows.py` assembles into
  `mutation.yml`, `r-mutation.yml` and `mutation-review.yml`. The workflows
  are the source of truth now; edit them directly or keep the two in step.
- `runs/`: the change sets (`*.tsv`, path and line) and results of the
  local zumsgpack runs.
- `raw-notes.md`: the running notes, unedited.

## Next step

1. Finish pilot run 4 and the classes.R check.
2. Close the pilot and delete its branches.
3. Rebase on main (#176), regenerate and retest.
4. Delete `notes/`, mark r-actions#175 ready, and merge when every check has
   passed or been skipped.
5. Publish v1.58.0, which moves v1.
6. File the zumsgpack survivors issue. Do not roll the callers out across
   packages.
