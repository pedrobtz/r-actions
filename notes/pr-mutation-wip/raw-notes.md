# Google-style diff-scoped mutation testing: notes (started 2026-12-28)

Scratch: a session scratch directory (not kept); its scripts and run data are copied beside this file.
Prior trial notes: ../mutation-trial-notes.md (r-actions#173 Elements report; muttest 84 min whole R/)

## Context (08:10)
- r-actions main 456d5e7, latest tag v1.57.0; v1 moved by release.yml on publishing a GitHub release vX.Y.Z (no CONTRIBUTING; CLAUDE.md "Releasing")
- r-actions#173 (Elements report) CLOSED unmerged.
- zumsgpack 0020ee6; C mutation = Mull on fuzz/mutation_check (R-free driver) over zmp_walk/head/status.c only; weekly caller mutation.yaml
- Convention: scripts inline in run:, tests extract by step id. Write-scoped work = separate opt-in workflow (report.yml precedent). Linter WRITERS + GATED/UNGATED.
- Design decision: C PR mode = new input on mutation.yml (weekly path unchanged by default); R = new r-mutation.yml; posting = new mutation-review.yml (pull-requests: write) called as a 3rd job (one review per run for C+R).

## Step 1: R tool, source verification
mutator (PRL-PRG) HEAD cace5df 2026-12-28 (0.4.0.9000); tag v0.4.0 = b900cc0 (2026-12-20); CRAN 0.3.1 2026-11-17
- diff: `changes=` + git_changes()/diff_changes() (R/changes.R) added 2026-12-19/20 -> v0.4.0 only; NOT in CRAN 0.3.1 (NAMESPACE has no git_changes)
- changes_scope lines|functions; overlap test done AFTER location refinement (mutator.R ~l.276)
- per-line: none. sampling: max_mutants (random), target_margin. Hook: internal sample_mutant_specs(specs,...) gets all specs (src, info, loc, mutant_file) before materialisation/tests -> can pre-select one per line.
- operators: `operators=` ids/families with -removal; registry R/operators.R (rel_boundary, cond_negate, logic_swap, named_arg_drop, return_null, ...)
- output: R list; package_mutants[[id]]$mutation_loc = file_path,start_line,start_col,end_line,end_col,details("'>' -> '>='"),operator_id; status KILLED/SURVIVED/HANG. No JSON writer (CI script writes summary JSON); we serialise ourselves.
- testthat 3: in-process load_all + test_dir with harness args; compiled code compiled once in source pkg, src/ symlinked into mutant copies.
- coverage-guided: per_test backend (HEAD default; v0.4.0 has record_tests|per_file), fail_fast default TRUE, calibrated timeouts.
- LOCATION CAVEAT: engine reports enclosing top-level expr; refined by imputesrcref (optional, GitHub only) or nearest {-statement. Probe: leaf ops precise (rel_boundary 2-2), but stmt_delete/cond_negate/logic_swap report whole enclosing stmt (2-8). With imputesrcref the stmt_delete of a statement inside if-body gets 2-8 though the keep.source fallback would give 4-4 (picks imputed brace first).
muttest 0.3.0 (last commit 2026-07-21): no diff support (plan can be subset by hand), no default operator set, treesitter exact locations, Stryker JSON, timeout bug #15 OPEN.

## Step 1 measurements (local Mac, 6 cores, mutator HEAD cace5df + imputesrcref 6fb4435)
- driver: scripts/r-mutation.R (hooks mutator:::sample_mutant_specs for per-line choice before tests; mutator:::collect_mutant_specs under LC_CTYPE=C)
- i103 set (7 lines), PER_LINE=1, before locale fix: 34 candidates, 4 chosen, all survived; 221 s (baseline 81 s covr per_test, exec 49 s)
  found: annotate.R:51 return_null (gap 2), decode.R:267 bool_flip (gap 5), encode.R:165 bool_flip (gap 6), read.R:148 rel_boundary `<=`->`<` (same line as gap 7, different operator)
  classes.R: 0 mutants: "C_mutate_file error: bidi formatting not allowed" -- deparse("\u202a") in UTF-8 locale emits raw char, parse refuses (classes.R:511 has "[\u061c...\u202a-...]"). Under LC_CTYPE=C: 697 mutants. => mutator limitation (not filed upstream).
- Mull 0.35.0: gitDiffRef+gitProjectRoot in MULL_CONFIG (rust/mull-filters git_diff_filter.rs: libgit2 diff base tree -> WORKDIR, -U0, both frontend and runner). No &&/|| mutator in 0.35.0 (cxx_logical = remove_negation only; negate_mutator experimental). cxx_calls = remove_void_call + replace_scalar_call.
- zumsgpack weekly C run: ~2 min (52054135088: 190 mutants)
- C-locale workaround REVERTED: in C locale deparse writes "<U+202A>" (lossy) -> every classes.R mutant carries a broken bidi regex -> false kills (gaps 3,4 "killed" in i103-all). Driver now names unmutatable files instead.
- Rscript reads the script incrementally: never edit scripts/r-mutation.R while a run uses it (i103-all run died at the end because of an edit; JSON was written).
- i103 ALL mutants (PER_LINE=99, C-locale run, 6 cores): 67 generated, 49 on lines, 34 killed, 13 survived, 2 hang; baseline 79 s, exec 167 s, total 372 s wall.
  Found gaps 1 (classes.R:356 cond_negate), 2 (annotate.R:51 return_null), 5, 6, 7 (read.R:148 logic_swap) => 5/7; 3,4 killed falsely by locale corruption.
- i103 ONE per line: gaps 2, 5, 6 + read.R:148 rel_boundary `limit <= 0`->`limit < 0` (unflagged gap: limit exactly 0). classes.R not mutable in UTF-8 (macOS); check Linux in pilot.
- dry selections (DRY_RUN): pr12 15 of 40 (3 arid: warning(w, call.=FALSE) text), pr7 12 of 53, pr5 10 of 33; many stmt_delete (only candidate on assignment lines)
- review.py written (scripts/review.py): one review per run, keep still-valid earlier comments, delete stale, feedback table, fork => summary only.
- REALISTIC PR timings (local Mac, CORES=4, one per line, mutator HEAD):
  pr12 (PR #12's 40 surviving lines, 2 files): 40 candidates, 15 chosen, 10 killed 5 survived; 185 s wall (baseline 76 s, exec 21 s, ~87 s compile x2 + setup)
  pr7 (PR #7, 55 lines): 53 cand, 12 chosen, 7 killed 5 survived; 231 s wall (baseline 75, exec 56)
  vs muttest whole R/: ~84 min.
  Notable survivors: zu_source.R:91 deleting `for (w in why) warning(w, call.=FALSE)` (warnings never re-raised in tests); annotate.R:35 & decode.R:265 deleting zmp_arg_flag() validation; annotate.R:58 max->min hex width.

## Step 2/3 build (r-actions branch mutation-pr, local)
- scripts/build-workflows.py assembles mutation.yml (PR mode: changed-lines-only, arid, priority; output mutants), r-mutation.yml, mutation-review.yml from scripts/*. lint OK (WRITERS + GATED/UNGATED updated).
- 2026-12-28: tests/check-mutation-pr.sh (parts select review mull r); fixtures tests/fixtures/mutation-pr/{c,rpkg,mull.log}. select+review 38 ok locally; r part ok locally (7.5 s, 4 mutants: line 3 rel_boundary survived, 5/11/12 killed, line 4 message arid). mull part CI only.
- Broke 4 ways (arid printf dropped, killed-wins dedupe removed, keep logic removed, bot filter removed): each fails a check. Dedupe needed log reorder (first binary survives remove_void_call on line 17).
- review.py: added diff_lines() pre-filter (pulls/files patch) so one off-diff comment cannot sink the review (422); seconds None -> "".
- self-test.yml jobs: mutation-pr (clang/llvm; select review mull), r-mutation (setup-r + deps in fixture rpkg with mutator@cace5df, imputesrcref@6fb4435, covr).
- examples/mutation-pr.yml; README sections (mutation PR mode, r-mutation.yml, mutation-review.yml). mutator: 31 operators, 19 default; line_delete never chosen.
- zizmor 1.33.1 clean; lint OK.
- Pilot: zumsgpack branches mutation-pilot-base (ddb3acf: caller @mutation-pr, other workflows removed), mutation-pilot-change; PR #104 (base mutation-pilot-base). r-actions mutation-pr at f5b5cf0.
- r-actions rebased on 2bc465a (#174 gate change), regenerated; commit b92537e; PR r-actions#175 opened (label enhancement).
- PILOT RUN 1 (zumsgpack run 52251952913, PR #104 head e3e88f9, r-actions f5b5cf0): success. c/mutation 7m17s (install 7m07s: apt mirror at 259 kB/s; build 2 s; mull-runner <1 s: 4 mutants on line 41 only -> gitDiffRef works with depth-1 merge base fetch), r/mutation 3m11s (setup-r 31 s, deps 65 s, mutate 85 s: 9 changed lines, 17 candidates, 7 arid, 3 run: baseline 39.6 s, exec 1.1 s), review 4 s. Review 6527563855 (empty body accepted): comments 5071644106 R/args.R:114 `x <= 1000` -> `x < 1000`; 5071644111 src/zmp_status.c:41 `return i >= 7 && i <= 10;` -> `return i > 7 && ...`. Both on the right lines. stmt_delete of stop() chosen on line 112 and killed (not arid). 
- self-test run 52252196390: mutation-pr job failed: tests/fixtures/mutation-pr/mull.log not committed (user's global gitignore *.log) -> renamed mull-report.txt (1418f68). r-mutation self-test job passed in CI (2m43s).
- Docs PR #105 (ci:docs label): runs 52253656047, 52253657773 all jobs skipped, no runner. Label removed -> run 52253759677: only the two docs-only gate jobs (4 s, 8 s), mutation+review skipped.
- PILOT RUN 2 (52253622720, head e81b590, boundary tests added): success. c/mutation 23 s total (apt fast this time: 126 MB in 4 s), all 4 Mull mutants killed; r/mutation 2m57s (mutate 101 s: baseline 47.4 s, exec 1.3 s), 3 killed. review: both earlier comments DELETED (5071644106, 5071644111); the review shell 6527563855 vanished from the reviews list once its comments were gone. Replay of review.py with the run's exact RESULTS: "Earlier survivors: 2 now killed, 0 still survive" + table.
- Changed: summary header counts lines (Mull 4 run / 1 line); summary also printed to log (API has no summary). r-actions commit after de1f6fa.
