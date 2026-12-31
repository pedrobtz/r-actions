# Lean pull requests

**Status:** accepted, 2026-12-31. Step 1 is in this repository; step 2 is a
sweep over the packages.

## Why

One push to an unlabelled pull request started 30 jobs in zutable, 53 in
zuhttp and 59 in zukomp (78, 78 and 165 runner-minutes, measured 2026-12-31).
Pull requests were 64% of the portfolio's workflow runs in the last two weeks
of December, and a fifth of those runs were cancelled. The default was the
expensive one: less ran only if someone remembered a label.

## What should happen

| Event | What runs |
|---|---|
| Push to a pull request | one R CMD check, Ubuntu R-release |
| Documentation-only push | no checks |
| `full-ci` added when the pull request is ready | the full set, once, within the pull-request budgets |
| A push after that | one check again; remove and re-add the label for another full run |
| Weekly schedule, manual run | everything, at full length |

Only the quick check is required to merge. A C or C++ change can merge without
`full-ci`; a memory fault or a macOS or Windows failure may then first show in
the weekly run. That is the accepted trade.

Not goals: new tiers (v2, #102), and any change for a repository that does not
opt in.

## Approaches

- **A repository variable, then trimmed triggers (chosen).** The gate already
  has this behaviour for private repositories. v1 stays compatible, and
  deleting the variable undoes it.
- **Draft pull requests as the switch.** Needs an edit in every caller first,
  and a push after "ready" still has to be decided.
- **v2 tiers.** The same policy in a much larger migration.
- **Repository settings alone.** They can require or delay checks, not choose
  which workflows a push starts.

## Step 1: r-actions

- [x] `changes` job, all 17 copies: with `R_ACTIONS_PR_CI` set to `lean`, a
  pull request without `full-ci` is treated as `ci:minimal`. On `synchronize`
  the `full-ci` label does not count. It counts on every other event, not only
  its own `labeled`: another label added during a full run starts a new run
  that cancels the first, and must not replace it with the quick check.
- [x] `coverage.yml`: the same rule in its jobs' `if:`.
- [x] `scripts/setup-pr-ci.sh`: sets the variable and creates the label.
- [x] Cases in `tests/check-gate.sh`; `tests/check-pr-ci.sh` for the rest.
- [x] README: "Lean pull requests".

The settle timer (#191) is first released together with this. Its trial on
zusmt was stopped before a pushed run finished, so a second push to #194
checks the case every package is in: `settle` is true and the repository has
no `ci-settle` environment. A lean pull request never settles.

## Step 2: the packages

- [ ] Try the variable on two or three packages after the release.
- [ ] Set it across the portfolio.
- [ ] Heavy callers drop `synchronize`, `opened` and `reopened` from their
  `pull_request` types and test for `full-ci` in the calling job's `if:`, so
  that a push starts no gate job.
- [ ] Coverage and pkgdown run on main only (maintainer, 2026-12-31): drop
  `pull_request` from both callers, as the examples have.
- [ ] Decide the packages' own workflows one by one; the variable does not
  reach them.
- [ ] Require `R-CMD-check / tier gate` alone. `setup-tier-gate.sh` requires
  every caller's gate, and one that no longer runs on a push would block
  every merge.
