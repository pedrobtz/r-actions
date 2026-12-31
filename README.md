# r-actions

Reusable GitHub Actions workflows for R packages. `r-cmd-check.yml` is the
standard `R CMD check`, run across the GitHub runners *and* the CRAN-like
containers that an ordinary [r-lib/actions](https://github.com/r-lib/actions)
matrix cannot reach. The rest cover test coverage, memory safety, undefined
behaviour, and static analysis.

## Versioning

Workflows are released under [semantic versioning](https://semver.org/). Pin
consumers to a major-version tag (e.g. `@v1`) to receive backwards-compatible
updates automatically, or to an exact tag (e.g. `@v1.0.0`) to lock a specific
release. Avoid `@main`—it tracks the development tip and may contain breaking
changes.

Publishing a `vX.Y.Z` release moves `vX` to it automatically
([`release.yml`](.github/workflows/release.yml)); prereleases, and releases
older than the newest in their line, leave it where it is.

See [Releases](https://github.com/pedrobtz/r-actions/releases) for the full
changelog.

### Artifacts

Every artifact these workflows upload is kept for 7 days, not GitHub's
default 90. Artifacts count against the account's Actions storage, which is
0.5 GB on the free plan, and an account with many packages fills it within
days. Whole check directories (`check-*`, `valgrind-check`, `check-rcnst`,
`check-rlibro`, `arch-*`) are uploaded only when the job fails. The small
reports (sanitizer logs, fuzz findings, rchk and analyzer output, vnu) are
uploaded on every run. An upload never fails its job: no job reads
another's artifacts, so each is there for a person to read, and when the
storage is full anyway the check's own result stands, with the upload's
error as an annotation. `tests/lint-workflows.py` enforces all three rules.
The one exception to "no job reads another's" is `exchange.yml`, whose second
half reads the files of the first; there a leg whose upload was refused fails
the jobs that should have read it.

### Supply chain

A caller at `@v1` runs every third-party action these workflows use, with its
own token. So each one is pinned to a full commit SHA with its version in a
comment, never to a tag that can be moved. Dependabot updates the pins weekly,
once a release is a week old. Checkouts do not leave the job token in
`.git/config`. The exceptions are the jobs that push or fetch with git
(`coverage.yml`'s badge, `cran-release.yml`, `pkgdown.yml`, `vendor.yml`).
Caller inputs reach scripts through `env:`, never through `${{ }}` pasted
into the script.

The `zizmor` job in [`self-test.yml`](.github/workflows/self-test.yml) holds
all of this on every pull request. It also checks that each pinned commit
really belongs to the repository it names, and that no pinned version has a
published advisory. The r-hub container images are the deliberate
exception: they stay at `:latest` because they track CRAN's r-devel
flavours.

## Workflows

### `r-cmd-check.yml` — R CMD check, runners and CRAN-like containers

The standard check, in one workflow, across both the GitHub-hosted runners and
the R-hub containers built to match CRAN's r-devel Linux flavors. Fails on a
WARNING on every leg.

```yaml
jobs:
  R-CMD-check:
    uses: pedrobtz/r-actions/.github/workflows/r-cmd-check.yml@v1
```

Two jobs, covering the two halves of CRAN's
[flavor list](https://cran.r-project.org/web/checks/check_flavors.html):

| Job | Legs | CRAN flavors |
|---|---|---|
| `runners` | macOS, Windows, Ubuntu release + oldrel-1 | the macOS, Windows and release/oldrel Linux flavors |
| `containers` | `clang23`, `ubuntu-clang`, `ubuntu-gcc16` | `r-devel-linux-x86_64-debian-clang`, `r-devel-linux-x86_64-debian-gcc` |

**Two legs you add for CRAN.** The default has no Windows R-devel leg, which is
what win-builder checks and nothing else here covers, and no leg builds the PDF
manual, so an Rd that LaTeX cannot typeset, such as a raw `λ` in a title, is
first seen by CRAN. A package bound for CRAN passes both:

```yaml
    with:
      runners: |
        [{"os": "macos-latest", "r": "release"},
         {"os": "windows-latest", "r": "release"},
         {"os": "windows-latest", "r": "devel"},
         {"os": "ubuntu-latest", "r": "release", "manual": true},
         {"os": "ubuntu-latest", "r": "oldrel-1"}]
```

`"manual": true` installs LaTeX on that leg and drops `--no-manual` from `args`
and `build-args` there. Put it on an Ubuntu or macOS row. The other jobs keep
`--no-manual`: their images have no LaTeX.

**Tests in random order.** `shuffle-tests: true` runs the testthat suite once
more in the full profile, on the first `runners` leg, with the tests of each
file shuffled. A test that needs an earlier one to have run then fails. The log
prints the seed and the line that repeats the order; a rerun of the same run
repeats it too. It needs testthat 3.3.0.

The `containers` job is the part an ordinary matrix cannot do. Those two
flavors differ from any GitHub runner in the **compiler**: clang 23 building C
as `-std=gnu23`, and GCC 16. `ubuntu-latest` carries neither — its clang still
defaults to C17 and its GCC is several majors behind — so a diagnostic that
exists only in the newer compiler, or only in the newer language standard,
stays invisible until CRAN's incoming pretest reports it. That is a rejected
submission rather than a red check.

It matters most for a package that compiles bundled third-party C. Upstream
code is written against the compilers upstream tests on, and the gap arrives
as someone else's warnings in your check log.

**The default `runners` matrix has no R-devel Linux row**, unlike the standard
r-lib/actions template. The `containers` job is R-devel on Linux already, on
the compilers CRAN actually uses; a row pinning R-devel to the runner's own
GCC matches no CRAN flavor. Add it back if you want a plain R-devel leg as
insurance against a stale container image.

**Each container compiles the way its CRAN flavor does.** No image ships
CRAN's flags: `ubuntu-gcc16` and `ubuntu-clang` compile at `-g -O2` with no
`-Wall`, and `clang23` and `gcc16` carry clang-style `-O3` lines of their own.
zuproto 0.1.0 passed every leg and then drew a significant `-Warray-bounds`
warning on CRAN's `r-devel-linux-x86_64-fedora-gcc`, a `-Wall` warning no leg
compiled with. So `container-makevars` defaults to `cran`: a profile per image
that sets its flavor's CPPFLAGS, compiler standard and every per-standard
flags variable with `=`, so nothing of the image's own leaks through.

| image | CRAN flavor | compiler | flags, from the profile |
|---|---|---|---|
| `clang23` | fedora-clang | clang 23, libc++ | `-std=gnu23`, `-std=gnu++20`, `-O3 -Wall -pedantic`, FORTIFY=3, `-frtti`, CRAN's `-Wno-…` |
| `ubuntu-clang` | debian-clang | clang 23, libstdc++ | `-std=gnu23`, `-g -O3 -Wall -pedantic`, FORTIFY=3 |
| `ubuntu-gcc16` | debian-gcc | GCC **16.0.1 pre-release** | `-g -O2 -Wall -Wstrict-prototypes -pedantic -mtune=sandybridge`, FORTIFY=3 |
| `gcc16` (opt-in) | fedora-gcc | GCC 16.2.1, CRAN's own build | the published flags, hardening and `-Werror=` included, `-mtune=znver5` |

Sources, read 2026-11-30: the Fedora flavors publish their configuration
(<https://www.stats.ox.ac.uk/pub/bdr/Rconfig/>); the Debian ones publish none,
so their flags are taken from the compile lines in their install logs, C from
jsonlite's and C++ from Rcpp's. Compiled in each image, a probe package's
compile lines match those flavors' flag for flag, `-mtune` aside.

**`-mtune` names CRAN's CPU, not the runner's.** CRAN passes `-mtune=native`
on its GCC flavors, which on a runner would tune for whatever CPU GitHub
assigned. Tuning changes the cost models, so inlining and with it warnings such
as `-Warray-bounds`, and never the instruction set, so the profiles name the
machines CRAN reports: `znver5` for fedora-gcc's AMD EPYC 9455, `sandybridge`
for debian-gcc's Xeon E5-2690. When CRAN changes hardware, these change.

**Every language standard gets its flags.** R picks the variable by the
standard a package asks for: `CFLAGS` for default C, `C17FLAGS` under
`USE_C17`, `CXXFLAGS` for default C++, `CXX17FLAGS` under `CXX_STD = CXX17`.
Measured with a probe package per standard, the old `CFLAGS`-only default left
`-Wall` off five of six. A flavor's unpublished standards take its nearest:
`C23FLAGS` as `CFLAGS`, older C as `C17FLAGS` (without `-Wstrict-prototypes`,
which CRAN's `C17FLAGS` omit), every C++ standard as `CXXFLAGS`. `clang23`'s
`CXX` drops R's `-std=gnu++20`, and clang 23 defaults to C++17, so its profile
restores it; `CXX_STD = CXX17` still gets `-std=gnu++17`.

**Fortran on `clang23`.** The image compiles with flang but neither links
flang's runtime nor sets `FCFLAGS`
([r-hub/containers#130](https://github.com/r-hub/containers/issues/130)), so a
package that calls the runtime failed to load and `.f90` files lost the
image's flags. The profile adds both. The job logs `FC`, `FFLAGS`, `FCFLAGS`
and `FLIBS` beside the C flags.

**What still differs.** `ubuntu-gcc16` is a GCC 16.0.1 snapshot where CRAN runs
Debian's 16.2.0, and Ubuntu's GCC enables hardening by default
(`-fstack-protector-strong` and friends) that Debian's does not; `gcc16` is the
leg with a CRAN-exact compiler. `clang23` is Ubuntu, not Fedora. And
`CPPFLAGS` keeps each image's own include path.

Any other image gets CRAN's warning flags on top of its own (`-std=gnu23`,
`-Wall -pedantic`, `-Wstrict-prototypes` on current C). Any other value of
`container-makevars` is appended as given to every image, as before `cran`
existed; `""` takes the images as they ship.

The lines are **appended to whatever user Makevars the image already uses**,
never written somewhere new and pointed at with `R_MAKEVARS_USER`. That
variable *replaces* the user Makevars rather than adding to it, and `clang23`
configures its entire toolchain there — `COPY Makevars /root/.R` plus
`ENV R_MAKEVARS_USER=/root/.R/Makevars`, with no `Makeconf` patching at all.
Repointing it threw that away and fell back to `Makeconf`'s gcc, so a
container named `clang23` checked with GCC and passed. The profiles' `=` lines
come after the image's own, so they win; `CC +=` and `CXX +=` keep the image's
compiler.

Every container run logs the image's `CC`, `CXX`, `CPPFLAGS`, flags and resulting
`__STDC_VERSION__` before checking, so "is this image really the flavor I
think it is?" is answerable from the log rather than from a debugging round
trip. That step is how the mismatch above was found.

Optional inputs:

```yaml
    with:
      containers: '["clang23", "ubuntu-clang", "ubuntu-gcc16"]'  # default; '[]' skips
      container-makevars: cran                         # default: a CRAN profile per image; "" as-is
      nosuggests-makevars: cran                        # default: fedora-gcc's profile; "" as-is
      runners: |                                       # default
        [{"os": "macos-latest", "r": "release"},
         {"os": "windows-latest", "r": "release"},
         {"os": "ubuntu-latest", "r": "release"},
         {"os": "ubuntu-latest", "r": "oldrel-1"}]
      args: 'c("--no-manual", "--as-cran")'            # default
      build-args: 'c("--no-manual")'                   # default, runners only
      timeout-minutes: 45                              # default
      env: |                                           # extra env for the check steps
        MYPKG_SLOW_TESTS=true
      pre-install: Rscript tools/ci-binaries.R         # default empty; see below
      rust: false                                      # default; see below
      rust-workspace: src/rust                         # default; ignored unless rust
      allowed-warnings: |                              # default empty; see below
        Rust compilation
      fail-on-skips: false                             # default; see below
      allowed-skips: ""                                # default; see below
      profile: full                                    # default; see Usage
      quick-runners: '[{"os": "ubuntu-latest", "r": "release"}]'  # default
      quick-containers: '["clang23"]'                  # default
      settle-environment: ci-settle                    # default; "" never waits
```

**The Windows runners are overridden to compile the way CRAN's Windows
flavors do.** Measured with the job's own toolchain record: Rtools' R
compiles with GCC 14.3.0, CRAN's own, and `-O2 -Wall -std=gnu2x -mfpmath=sse
-msse2 -mstackrealign`; CRAN's `r-devel-windows-x86_64` puts `-pedantic
-Wstrict-prototypes` in front of exactly those. `runner-makevars-windows`
adds them by default, along with `-pedantic` for every C++ standard (CRAN's
Windows C++ line is `-pedantic -O2 -Wall ...`). R itself picks the file (`tools::makevars_user()`);
with none, a new one is written and `R_MAKEVARS_USER` points at it.

macOS needs nothing: the runner's R is CRAN's binary, and its flags are
`r-release-macos-arm64`'s, `-falign-functions=64 -Wall -g -O2`.

**The Linux runners are deliberately left alone.** Their `-g -O2` lacks
CRAN's `-Wall -pedantic -Wstrict-prototypes`, but adding them gives a false
alarm: the runner's GCC defines `__SSE4_1__` by default where CRAN's
compilers do not, so it builds SIMD code CRAN never compiles. On zuproto,
vendored `utf8_range_sse.inc` (compiled only under `__SSE4_1__`) failed both
Linux runner legs on `-Woverflow`, which no CRAN flavor can report. The
containers are the faithful copy of CRAN's Linux flavors; the Linux runners
answer the R-version question. `runner-makevars-linux` opts in anyway.

```yaml
    with:
      runner-makevars-windows: |                       # default; "" as-is
        CFLAGS += -pedantic -Wstrict-prototypes
        C23FLAGS += -pedantic -Wstrict-prototypes
        CXXFLAGS += -pedantic                          # and CXX17FLAGS ... CXX26FLAGS
      runner-makevars-linux: ""                        # default
      runner-makevars-macos: ""                        # default
```

Every runner leg logs `CC`, `CXX`, the flags and the user Makevars R will
read, before checking.

`containers` takes any name from <https://r-hub.github.io/containers/>.
`ubuntu-next` and `ubuntu-release` are CRAN-like too, but sit closer to what
the `runners` job already does. `build-args` reaches the `runners` job only:
the container images carry no LaTeX and no vignette-compaction tooling. The
`nosuggests` job additionally builds with `--no-build-vignettes`, since that
image installs no Suggests and so has no vignette engine to build with.

**`nosuggests` also compiles as CRAN's `r-devel-linux-x86_64-fedora-gcc`
does.** Its image is Fedora 44 with GCC 16.2.1, that flavor's exact compiler,
shipped with `-g -O2` alone, and `nosuggests-makevars` defaults to the same
`cran` profile as `gcc16`. On zuproto 0.1.0 the install step was OK in the
image as shipped and WARNING with the profile, listing exactly the two
`-Warray-bounds` lines CRAN's fedora-gcc reported. Set it to `""` to take the
image as it ships.

#### A dependency that is not on CRAN

Name its repository in `DESCRIPTION`, as CRAN asks:

```
Additional_repositories: https://pedrobtz.r-universe.dev
```

Every job that installs the package's dependencies adds those repositories
after its own, except `arch.yml`, whose `install-dependencies` input is its own command. pak
does not read the field itself, so before this a package needed a `.Rprofile`
that set `options(repos)`
([#162](https://github.com/pedrobtz/r-actions/issues/162)). A `.Rprofile` in
the repository still takes the place of the job's, repositories included, so
remove one that is there only for this.

#### `pre-install` — a heavy Suggests with no R-devel binary

A dependency with no binary for the job's R is built from source. For most
packages that costs seconds or minutes. For a few it does not fit at all:
duckdb took 45 minutes on `clang23` and ran `ubsan (gcc)` out of its 60, in
zuarrow's first run with it in Suggests.

Where a job looks for binaries decides whether it needs help:

| Jobs | R-devel binaries |
| --- | --- |
| `containers`, `nold`, the ASan containers | [r-hub/repos](https://github.com/r-hub/repos), a few hundred common packages, duckdb among them. `clang23` and `clang-asan` have a repository of their own, built against libc++, since 2026-10-19 |
| the UBSan legs, an R-devel row in `runners` | not r-hub's; assume none |

r-hub's repositories follow CRAN closely. A version they have not built yet, or
a package they do not carry, is built from source there too.

r-hub's Ubuntu images stopped listing that repository when they moved to Ubuntu
26.04 on 19 October 2026, and every dependency was built from source: 47 of 47
for zucbor, which had built none the week before. The jobs above now add the
repository themselves when the image does not list it, before `pre-install`
runs. An image that lists it, or that r-hub has no binaries for, is left as it
is. The libc++ images also get `liburiparser1`, which r-hub's arrow needs there
and they lack; without it arrow installs but does not load, and tests that need
it skip.

`pre-install` is a shell command run just before each of those jobs
installs the package's dependencies, so a caller can put in a binary first.
pak keeps an installed package that satisfies `DESCRIPTION` (`upgrade =
FALSE`), and the install that follows leaves it alone.
It runs where that install looks: in the containers that cache their
dependencies (`container-cache`), after the job's library is prepared and
restored from the cache, with `R_LIBS` pointing at it, so a plain
`install.packages()` puts the binary in that library, the restore cannot
overwrite it, and the cache saves it with the rest. v1.59.0 ran it before
`R_LIBS` was set, and the binary went to the user library, where pak did not
count it (#182); install into the default library and it lands in the right
place in every job.
[cran.r-universe.dev](https://docs.r-universe.dev/install/binaries.html)
builds Linux binaries of CRAN's releases for R-release and R-devel, on the
runners' `noble` among others:

```r
# tools/ci-binaries.R
if (R.version$status != "Under development (unstable)" ||
    Sys.info()[["sysname"]] != "Linux") quit(save = "no")
# An r-hub image has a repository of its own, built for its C++ library.
if (any(grepl("r-hub/repos", getOption("repos"), fixed = TRUE))) quit(save = "no")
os <- readLines("/etc/os-release")
codename <- sub(".*=", "", grep("^VERSION_CODENAME=", os, value = TRUE))
rv <- paste(R.version$major, sub("[.].*", "", R.version$minor), sep = ".")
repo <- sprintf("https://cran.r-universe.dev/bin/linux/%s-%s/%s/",
                codename, R.version$arch, rv)
install.packages("duckdb", repos = repo)
```

The command decides which legs it applies to, and a leg it does nothing for
falls through to the ordinary install. For a package r-hub does not carry, leave
out the second `quit()`. It does not run in `nosuggests`, which exists to check
without the Suggests.

#### `rust: true` — R packages wrapping a Rust crate

An R package whose `src/` holds a cargo crate needs three things no R
package needs, and every one of them is the same three steps copied between
repositories. `rust: true` does them: installs rustup's stable toolchain
rather than whatever the image ships, caches the build against
`rust-workspace` (`src/rust` by default, which is where the r-rust templates
and the packages following them put the crate), and — the one that is easy
to miss — adds the **windows-gnu target** on the Windows leg.

```yaml
jobs:
  R-CMD-check:
    uses: pedrobtz/r-actions/.github/workflows/r-cmd-check.yml@v1
    with:
      rust: true
      allowed-warnings: |
        Rust compilation
```

That Windows step is not a nicety. `rustup` on Windows defaults to an MSVC
host, R links with Rtools' GNU toolchain, and an MSVC staticlib cannot be
linked by Rtools. Without `rustup target add x86_64-pc-windows-gnu` the leg
fails at link time with an error naming neither cargo nor the target, which
is a bad afternoon for anyone meeting it for the first time.

In the `containers` job the toolchain arrives through rustup's installer,
because the r-hub images carry no cargo at all. The job is still worth
running for such a package: the Rust is compiled by rustc either way, but
the C shim that talks to R's API is compiled by the container's clang or
gcc, and that shim is exactly where the PROTECT and unwind bugs live.

#### `allowed-warnings` — one warning excused, the rest still fatal

`error_on = "warning"` is this workflow's contract, and a package with a
Rust crate cannot meet it. `tools:::.check_packages$check_rust()` greps the
*install log* for `Downloading crates ...` and is not gated on `--as-cran`,
so any package that resolves crates online — a development version with no
published vendor archive, or one that sets `NOT_CRAN` — emits

```
* checking Rust compilation ... WARNING
  Downloads Rust crates
```

on every leg, on every run. The usual repair is `error-on: '"error"'`, and
it is a bad trade: it also stops the job failing on the compiler
diagnostics that surface as the "significant warnings" WARNING, which are
the single most common reason CRAN's pretest rejects a submission.

`allowed-warnings` names the warnings you accept, one per line, matched
against the name in `* checking <name> ... WARNING`. `error_on` drops to
`"error"`, and a step after the check re-reads `00check.log` and fails on
any warning that is *not* listed. Strictness moves rather than disappears —
the same shape, and the same argument, as `rchk.yml`'s `baseline` and
`valgrind.yml`'s `suppressions`.

```yaml
    with:
      allowed-warnings: |
        Rust compilation
        compiled code
```

`compiled code` is the second entry a Rust package tends to need: Rust's
panic runtime references `abort`, and `R CMD check` reports it as
`Found '_abort', possibly from 'abort' (C)`. Removing it means dropping
`catch_unwind`, which is the thing stopping a Rust panic unwinding across
the C ABI — so it is excused rather than fixed.

Unlike an rchk baseline entry, a listed warning that *stops* appearing does
not fail the job. Check warnings are conditional on the flavor — a URL that
resolves from one runner and times out from another, a condition that is a
WARNING only under `--as-cran` — so a quiet entry is the normal case, not
evidence of staleness.

`sanitizers.yml` (its UBSan legs), `valgrind.yml`, `lto.yml` and
`cran-special.yml` (`rcnst`) run the same `rcmdcheck(error_on = "warning")`
and take the same input, with the same matching and the same gate. A warning
excused here fails those jobs unless it is listed there too, so give each
caller the same list.

#### `fail-on-skips` — a skipped test is not a passed one

`R CMD check` is green however many tests were skipped. A suggested package
that failed to install on one leg, or a condition gone wrong, switches off
part of the suite there and nothing says so. With `fail-on-skips`, a step
after the check reads the count and the reasons testthat printed, and fails on
any reason that is not listed:

```yaml
    with:
      fail-on-skips: true
      allowed-skips: |
        On (Windows|Mac|Linux)
        On CRAN
```

One reason per line, matched whole, as an extended regular expression.
A listed reason that does not occur does not fail the job, as with
`allowed-warnings`. The log lists every reason with its count.

It covers the `runners`, `containers` and `nold` jobs. `nosuggests` is left
out, because skipping is what it is there to see. It needs `test_check()` with
its default reporter; output without testthat's count fails the job.

**The containers skip what `skip_on_cran()` guards.** `setup-r` sets
`NOT_CRAN=true` on the runners, and nothing does in the images, so those tests
run on some legs and not on others. Set `NOT_CRAN=true` in `env` to run them
everywhere, or list `On CRAN` to accept it.

### `coverage.yml` — Test coverage

Measures test coverage with [covr](https://covr.r-lib.org/), writes a
per-file breakdown to the job summary, and commits a self-hosted SVG badge to
`badges/coverage.svg` on gh-pages on every push to `main`/`master`, or on a
scheduled or dispatched run of the default branch (avoiding external badge
services). A repository with no gh-pages branch gets it at
`.github/badges/coverage.svg` on the triggering branch instead (see
`badge-branch` below). The badge colour thresholds are: green ≥ 90 %,
yellow ≥ 75 %, orange ≥ 60 %, red below 60 %. The badge is rendered from a
template in the workflow itself, so the job that can write to your repository
downloads nothing to do it.

It runs as two jobs. `coverage` runs covr — and so the package's tests, and
its dependencies — with a read-only token. `badge` holds the write token, runs
only on those events, and does nothing but render the SVG and commit it.

Coverage describes main, so the [example caller](#coverage) runs it there only,
weekly and on demand, and never on a pull request. A caller that keeps a
`pull_request` trigger still works: it measures, and commits no badge.

> **Note:** this workflow commits back to the repository, so the caller must
> grant `contents: write`. That grant is the ceiling for the whole workflow;
> only the `badge` job requests it.

```yaml
jobs:
  coverage:
    uses: pedrobtz/r-actions/.github/workflows/coverage.yml@v1
    permissions:
      contents: write
```

To display the badge in your README, add the following line (replacing
`{owner}/{repo}` with your repository):

```markdown
![Coverage](https://raw.githubusercontent.com/{owner}/{repo}/gh-pages/badges/coverage.svg)
```

`env` passes `NAME=VALUE` lines to the tests of both jobs, so a test path a
package normally skips is counted too
([#75](https://github.com/pedrobtz/r-actions/issues/75)). They are set before
the `native` job's instrumented build as well, so `MAKEFLAGS=-j4` builds it in
parallel.

#### `fail-under` — a floor on coverage

`fail-under: 80` fails the coverage job when the package's coverage (R and
native together, as covr reports it) is below 80%. The default, 0, never
fails. Set it a little under the current figure: a drop in coverage then
turns the next run on main red instead of only moving the badge.

#### `badge-branch` — where the badge is committed

The default, `badge-branch: auto`, commits the badge to `badges/coverage.svg`
on gh-pages whenever the repository has that branch. For a package with a
pkgdown site that is the natural target: it already takes bot pushes, a
default-branch ruleset does not cover it, and the default branch's history
gains no bot commit per run to conflict with open pull requests.

Before v1.41.0, `auto` kept the badge on the triggering branch unless that
branch's rules rejected a direct push. A package whose badge is still at
`.github/badges/coverage.svg` on `main` moves with the next run: copy the
current SVG to `badges/coverage.svg` on gh-pages, point the README at it, and
delete the old file.

Without a gh-pages branch, `auto` commits to the triggering branch and warns
when its rules would reject the push (pull requests, required status checks,
signed commits, update restrictions or deployments); the README then uses
`{owner}/{repo}/raw/main/.github/badges/coverage.svg`.

To choose explicitly, name the branch (and optionally the path); an empty
`badge-branch` always commits to the triggering branch, the behaviour before
v1.25.0:

```yaml
jobs:
  coverage:
    uses: pedrobtz/r-actions/.github/workflows/coverage.yml@v1
    permissions:
      contents: write
    with:
      badge-branch: gh-pages
      badge-path: badges/coverage.svg
```

**The pkgdown deploy must not force-push.** JamesIves'
github-pages-deploy-action does by default, and with both workflows running on
every push to main, a badge commit that lands between the deploy's checkout
and its push is overwritten without a trace. Set `force: false` on the deploy
step so it rebases instead; the badge job already retries when the deploy wins
the race. Keep `clean: false`, or list `badges` under `clean-exclude`, so a
deploy does not delete the badge as a file pkgdown did not generate.

A named branch must already exist. Once the badge goes to gh-pages, the
caller's `paths-ignore` filter for it is no longer needed either, since nothing
is committed to the branch that triggered the run.

#### `native: true` — coverage of the C, separately

covr measures R code. For a package that is mostly a C parser behind a thin R
wrapper, that number can look excellent while large parts of the C are never
executed by any test — and a `.covrignore` excluding the vendored sources,
which is the right call for a badge, leaves the question unanswered rather
than answering it.

```yaml
jobs:
  coverage:
    uses: pedrobtz/r-actions/.github/workflows/coverage.yml@v1
    permissions:
      contents: write
    with:
      native: true
```

A separate job builds with `--coverage`, runs the suite, and writes a per-file
gcov table to the job summary:

| File | Lines | Line cov | Branches | Taken at least once |
|:-----|------:|---------:|---------:|--------------------:|
| `src/parser.c` | 13 | 100.00% | 12 | 58.33% |

**Read the last column.** That row is real output from a small parser whose
tests only ever pass it valid input: every line runs, and well under half the
branches are ever taken. A parser's error handling is overwhelmingly
`if (err) goto fail;` — the line executes on the happy path, the branch does
not, and those paths are exactly where the interesting bugs are. gcov's
"Branches executed" counts a branch as covered when the instruction ran at
all, so the honest number is "taken at least once".

It is **not a badge, and not a gate unless you ask for one**. A low figure on
a vendored file may be entirely correct: a bundled library carries modules the
package never calls and cannot drop from the tarball. For C of your own, a
floor keeps a figure you have reached:

```yaml
      native-fail-under: 95          # lines; default 0, never fails
      native-branch-fail-under: 88   # branches taken at least once; default 0
```

Each is compared with the total over the files in the table, weighted by their
lines or branches, after `native-exclude`. Set them a little under the current
figures. With a floor set, a run that produced no coverage data fails too.

Below the table the job lists where the gaps are, because a percentage
cannot say which code is missing:

```
## Functions never entered
src/parser.c:2 never

## One-sided conditions: the line ran, some branch outcome never did
src/parser.c: 7 11

## Lines never executed
src/parser.c: 2-3 8 12
```

A one-sided condition is the shape the branch column counts: a line every
test runs, with a branch outcome none of them takes. The job summary shows
the functions (up to 50). The log shows all three lists, and the
`native-coverage` artifact holds them as `native-gaps.txt`.
`native-exclude` applies to the lists as well as the table.

`native-run` replaces the default (running each file in `tests/` the way
`R CMD check` does) when coverage should reflect something else — a
conformance corpus, a replay driver. `native-exclude` drops paths from the
table, matched as in `vendor.yml`; it is empty by default on purpose, since
how much of the vendored parser your tests actually reach is the question
worth asking. Note that `.covrignore` does not apply here — that is covr's,
and this job does not use covr.

### `sanitizers.yml` — UndefinedBehaviorSanitizer

Builds and checks the package under R-devel with UBSan, once with clang and
once with gcc, using the flags of CRAN's two UBSan flavors. It catches signed
integer overflow, misaligned pointers, out-of-bounds indexing, invalid casts
and similar. Every report from every process is collected, including processes
the tests spawn. The job **fails if there are any**, and lists each distinct
site with a count, the way CRAN's own logs do. Before running the suite it
verifies with `nm` that the installed shared object really is instrumented; C
with nothing in it for UBSan to check, such as `R_init_<pkg>` alone, passes when
every compile line carried the flag.

```yaml
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
```

Optional inputs:

```yaml
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
    with:
      r-version: devel        # default
      timeout-minutes: 60     # default
      ubsan-compilers: '["clang", "gcc"]'   # default; one leg each
      env: |                  # extra env for the install and the check
        MYPKG_SLOW_TESTS=true
        MAKEFLAGS=-j4
      pre-install: Rscript tools/ci-binaries.R   # default empty; as in r-cmd-check.yml
      allowed-warnings: |     # default empty; as in r-cmd-check.yml
        compiled code
```

`allowed-warnings` is [r-cmd-check.yml's](#allowed-warnings--one-warning-excused-the-rest-still-fatal):
the check warnings that are not to fail the UBSan legs, one per line, matched
against the name in `* checking <name> ... WARNING`. With a list, `error_on`
drops to `"error"` and a step re-reads `check/*.Rcheck/00check.log` and fails
on any warning not listed; the UBSan report gate is separate and unchanged.
The `asan` job needs no list: it runs `R CMD check` itself, which fails on an
ERROR and never on a WARNING.

`env` is set before the package is installed, in every job, so
`MAKEFLAGS=-j4` builds it in parallel on GitHub's four-core runners. Until
v1.60.0 it came after the install, which in the `asan` job is most of the job:
zusmt's ASan legs (OpenSMT and CaDiCaL, about 180 translation units) spent 13
of their 15 minutes installing on one core
([#179](https://github.com/pedrobtz/r-actions/issues/179)).

#### How this maps to CRAN's checks

CRAN publishes the exact configuration of its memory-access checks in the
[memtests README](https://www.stats.ox.ac.uk/pub/bdr/memtests/README.txt).
A package's check page lists any findings under "Additional issues".

| CRAN flavor | CRAN's flags | here |
|:--|:--|:--|
| clang-UBSAN | `-fsanitize=undefined -fno-sanitize=function` | `ubsan (clang)`, same flags, `-O2` |
| gcc-UBSAN | `-fsanitize=address,undefined,bounds-strict`, `-O2` | `ubsan (gcc)`, same flags without `address`; `asan (gcc-asan)` with it |
| gcc-ASAN | the same run as gcc-UBSAN | `asan (gcc-asan)` |
| clang-ASAN | `-fsanitize=address,undefined`, `-O3` | `asan (clang-asan)` |
| valgrind | `--use-valgrind`, R built with instrumentation level 2 | `valgrind.yml`, on a stock R |
| rcnst | `R_CHECK_CONSTANTS=5`, all code byte-compiled | `cran-special.yml` `rcnst` |
| rlibro | check against a read-only library | `cran-special.yml` `rlibro` |
| vnu | Nu HTML checker over `pkg2HTML()` output | `cran-special.yml` `vnu` |
| [M1-SAN](https://www.stats.ox.ac.uk/pub/bdr/M1-SAN/README.txt) (macOS arm64) | Apple clang, `-fsanitize=address,undefined` | not covered; run it locally, see below |

The two UBSan legs are not redundant. clang treats a trailing array of any
size as flexible, so it never checks one. gcc's `bounds-strict` checks each
trailing array against its declared size. The pre-C99 struct hack,
`T items[1]` allocated larger and indexed past its end, is therefore visible to
gcc only. Vendored C is full of that pattern.

CRAN never halts on a UBSan report. It prints the report and carries on, then
reads the logs. This job does the same through UBSan's `log_path`, which gives
every instrumented process its own report file. Without that, a finding in a
child process is only as visible as the child's stderr. If a test spawns
`Rscript` and compares its output, it fails with the diagnostic as the
"actual" value. If a test discards that output, the finding disappears.

**M1-SAN on your own Mac.** This one matters on its own terms, because arm64
makes different choices from x86-64: libmdbx's misaligned accesses gave M1-SAN
three sites where Linux gave five. On Apple silicon with the Command Line
Tools, point `R_MAKEVARS_USER` at a file containing

```make
CC=clang -fsanitize=address,undefined -fno-omit-frame-pointer
CXX=clang++ -fsanitize=address,undefined -fno-omit-frame-pointer
CXX17=$(CXX)
CXX20=$(CXX)
LDFLAGS=-fsanitize=address,undefined -Wl,-rpath,<directory of libclang_rt.asan*.so under: clang -print-resource-dir>
```

and install into a scratch library with `R CMD INSTALL --preclean`. Then run
the tests with `MallocNanoZone=0`, `UBSAN_OPTIONS=print_stacktrace=1` and
`ASAN_OPTIONS=verify_interceptors=0:detect_leaks=0`. The last setting is
needed because CRAN's M1-SAN R is itself built with ASan and yours is not. With
it, the ASan runtime arrives with your package rather than at launch, so UBSan
is complete but ASan's heap checks are off. The `asan` containers above cover
the heap. For mdbx this reproduced M1-SAN's log exactly: the same three sites,
and the same 1 failed / 987 passed.

`DYLD_INSERT_LIBRARIES` is the usual alternative to `verify_interceptors=0`,
and it does not survive `Rscript`. `Rscript` starts R through a shell script,
and macOS strips `DYLD_*` variables from any process started from a system
binary such as `/bin/sh`. The children a test spawns lose them too.

#### Fix the finding, not the flag

Code that is deliberate by design is where it's most tempting to switch a
check off: an intentional misaligned load, or an intentional index past the
end of an array. Don't. CRAN's flags are CRAN's, and a package-side
`-fno-sanitize=` changes nothing on CRAN's build machines.
[mdbx](https://github.com/pedrobtz/mdbx) 0.1.0 relaxed UBSan's alignment check
for its vendored library after measuring one site. CRAN then reported five.
Look for the library's own switch, or fix the source:

- **Misaligned access.** Many C libraries choose at compile time whether to
  dereference misaligned pointers directly. They often turn that off only when
  they detect a sanitizer, and CRAN's builds are not detected. Set the library's
  switch in `src/Makevars`: for libmdbx this is `-DMDBX_UNALIGNED_OK=0`. The
  byte-copy paths it enables compile back to single loads at `-O2`.
- **`index N out of bounds for type 'T [1]'`, gcc only.** This is the struct
  hack. Declare the array as a true flexible array member, `T items[]`, and
  add the old element count back wherever `sizeof` measured the header. Where
  the array sits in a union, where a flexible array member is not allowed,
  index it through a pointer: `((T *)(void *)p->items)[i]`.

`ubsan-suppressions` and `gcc-ubsan-flags` exist for checks outside CRAN's
set, not for quieting these.

#### Checking beyond CRAN's UBSan subset

The default flags are UBSan as CRAN configures it, which is the point: the
flavor that can reject a submission is the one worth matching. CRAN's set is a
subset of what UBSan offers, though, and the omitted checks are aimed at the
arithmetic a parser does constantly.

`extra-ubsan-checks` appends to the flags, in this job and in the `asan`
containers. `ubsan-suppressions` is a file of the cases you have looked at and
accepted.

```yaml
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
    with:
      extra-ubsan-checks: -fsanitize=integer
      ubsan-suppressions: tools/ubsan.supp
```

| flag | catches |
|:--|:--|
| `-fsanitize=integer` | unsigned overflow and truncation |
| `-fsanitize=implicit-conversion` | narrowing that silently loses data |
| `-fsanitize=local-bounds` | bounds on local arrays |

`integer` is the one with the best ratio. Unsigned overflow is *defined*
behaviour, so CRAN has no reason to check it, and it is still a bug when it
happens to a size, an offset or a depth counter — a package whose safety rests
on bounded counters is making a claim about exactly this arithmetic.

None of these can be on by default, because they fire on correct and
deliberate code: hash mixing wants wrapping, and a checked narrowing is still
a narrowing. Write the deliberate cases down instead, one `<check>:<file or
function>` per line:

```
unsigned-integer-overflow:src/hash.c
implicit-signed-integer-truncation:pack_header
```

Two things are worth knowing before you turn these on. First, like the
default set, they fail the job, and one run reports every site at once, so
adoption means reading one report and writing down the deliberate cases.
Second, they are clang spellings. GCC has no such groups, so the gcc leg and
`gcc-asan` skip them rather than failing to build, and say so in the log.
`gcc-ubsan-flags` is the GCC counterpart.

**Why no ASan here.** ASan instruments a package `.so` fine, but that `.so` is
`dlopen`'d into an R that is not itself instrumented. Making that work needs
`-shared-libasan`, an `LD_PRELOAD` of the runtime into R, and
`detect_leaks=0` — R does not free on exit, so leak detection reports the
interpreter rather than your package. Half-configured it finds nothing; fully
configured it is fragile across R versions. ASan belongs where the C code
links into a real executable: a libFuzzer target or a standalone replay
driver. UBSan has no such problem, because its shared runtime can arrive by
`DT_NEEDED` at `dlopen` time.

For heap errors in an R package, `valgrind.yml` below covers that ground on an
ordinary runner, and the `asan` job below covers it where ASan does work.

#### The `asan` job — AddressSanitizer, in the R-hub containers

Off by default. `asan: true` adds a second job to this workflow that runs the
package under ASan inside `ghcr.io/r-hub/containers/clang-asan` and
`gcc-asan`, verifies with `nm` that the installed shared object really is
instrumented, and fails on a diagnostic in the output as well as on a non-zero
exit.

```yaml
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
    with:
      asan: true
```

Everything the note above says is true of an ordinary runner. These images
have already done all three things it lists: `clang-asan` ships an R that is
itself a `devel-asan` build, and `gcc-asan` `LD_PRELOAD`s `libasan` from
inside the `R` and `Rscript` wrappers with `ASAN_OPTIONS='detect_leaks=0'` set
image-wide. Their R also compiles packages with
`-fsanitize=address,undefined` from its own `Makeconf`, so this job passes no
sanitizer flags of its own.

Optional inputs:

```yaml
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
    with:
      asan: true
      asan-containers: '["clang-asan", "gcc-asan"]'   # default
      asan-dependencies: false                        # default true; false = hard deps only
      asan-run: Rscript tools/sanitizer-exercise.R
```

`profile: quick` skips this job and keeps UBSan; see [Quick by default, full on demand](#quick-by-default-full-on-demand).

The default run is `R CMD check --ignore-vignettes`, on a tarball built without
vignettes: the job is about the C under the tests, and checking vignettes that
were never built runs code a vignette with `eval = FALSE` does not.

`asan-run` replaces it with a command of your own. The default path
is fine for most packages — measured at about two minutes on a package with
five Suggests, which pak resolved as binaries from the image's own repository
rather than building them. Reach for `asan-run` when that does not hold: a
Suggests with no binary for the image, a suite too slow to run instrumented,
or a package whose interesting paths are not the ones its tests spend time on.

A sanitizer earns its keep on error and unwind paths — where an R-level
`longjmp` skips whatever C had allocated — and an ordinary suite exercises
those only incidentally. A driver aimed at them needs no dependencies at all,
so pair it with `asan-dependencies: false`. That still installs the hard
dependencies (Depends, Imports, LinkingTo), since the package cannot be
installed without them; only the Suggests are skipped.

### `vendor.yml` — vendored-source guard

For packages that bundle third-party sources. Runs the package's own
verifier, and — on pull requests — fails when files under the vendored
directory change without the manifest and checksums changing too.

The PR half is the part a verifier cannot do on its own: reproducibility is
a property of the commit, not of the working tree, so a hand-edited vendored
file whose checksum was re-recorded to match it passes verification happily
and is still unreproducible from the manifest.

```yaml
jobs:
  vendor:
    uses: pedrobtz/r-actions/.github/workflows/vendor.yml@v1
```

Optional inputs:

```yaml
    with:
      vendor-dir: src/vendor                  # default
      verify: tools/vendor/verify             # default; skipped if absent
      must-update: |                          # default
        tools/vendor/manifest.tsv
        tools/vendor/checksums.sha256
```

**When the vendored files are not a directory of their own**, use `paths`
instead. It takes one entry per line, overriding `vendor-dir`: an entry with
no glob character is a directory prefix, anything else is matched as a shell
glob against each changed path.

```yaml
    with:
      paths: |
        src/cyaml*.c
        src/cyaml*.h
```

This is not a corner case. A package that bundles a C library and compiles it
with its own sources has both in `src/`, deliberately — `R CMD SHLIB` builds
one flat directory, and moving the bundled code into a subdirectory costs an
`OBJECTS` list and a GNU-make dependency. A directory prefix cannot say "the
bundled files and not mine", so the guard would either watch nothing or fire
on every commit, and a guard that fires on everything is one people learn to
ignore.

### `vendor-upstream.yml` — is the vendored library stale?

`vendor.yml` above guards against **drift** — someone editing the bundled
library by hand. It says nothing about **staleness**: the vendored copy being
an old version of something upstream has since fixed. A package can sit on a
pinned version indefinitely, every check green, while upstream ships a bounds
fix for the parser it bundles.

This is the gap Dependabot fills for npm and PyPI. Vendored C has none of that
machinery — no manifest a scanner recognises, no registry to query — so
vendoring trades a system dependency for the job of watching upstream
yourself, and this automates that half.

Run it on a schedule. It reads your pinned version, asks upstream what the
latest is, and opens an issue when they differ — editing that same issue on
later runs rather than opening a new one each week.

```yaml
on:
  schedule:
    - cron: "0 6 * * 1"
  workflow_dispatch:

jobs:
  upstream:
    uses: pedrobtz/r-actions/.github/workflows/vendor-upstream.yml@v1
    permissions:
      contents: read
      issues: write
    with:
      upstream-repo: tlsa/libcyaml
      current-version: sed -n 's/^CYAML_VERSION=//p' tools/vendor-cyaml.sh
```

`current-version` is a command rather than a path, because every package
records this differently and none should have to move it to adopt this — a
vendoring script holds it in a variable, a header as a `#define`, a manifest
in a column. A leading `v` is stripped from both sides.

It **never fails the check**. A new upstream release is information, not a
defect, and a red X on unrelated PRs is the kind of signal people route around
— including, eventually, the vendor guard sitting next to it. Set
`on-new-version: summary` to skip the issue and only write the job summary,
`include-prereleases: true` to count prereleases, and `labels:` to tag the
issue (left empty by default, because a label that does not exist in your
repository makes the API call fail).

**Following a long-term-support line.** By default "latest" is whatever
upstream released last. A package pinned to an LTS branch would then get an
issue for every feature release on the newer line, each closed with the same
reason — which is how a notifier becomes noise. `tag-pattern` restricts the
comparison to tags that match it:

```yaml
    with:
      upstream-repo: Mbed-TLS/TF-PSA-Crypto
      current-version: awk -F'\t' 'NR > 1 { print $3 }' tools/vendor/manifest.tsv
      tag-pattern: '^tf-psa-crypto-1\.1\.[0-9]+$'
```

Releases are searched first, then tags. A pattern that matches nothing
*does* fail the job: that is a typo in the caller, like an unreadable
repository, not news about upstream.

It also reports any **published security advisories** on the upstream
repository. That is best-effort: it is keyed on the repository rather than on
a package name in an ecosystem a vendored C library does not belong to, and a
project that publishes advisories elsewhere will show none here.

> **Note:** this workflow opens issues, so the caller must grant
> `issues: write` — even with `on-new-version: summary`. Without it the run
> ends in a `startup_failure` with no log. Closing the issue is respected: it
> is not reopened until upstream moves to another version.

### `revdep.yml` — reverse dependencies

For packages that other packages build against — most of all a header-only
library used through `LinkingTo`, where a consumer compiles your code into its
own shared object and finds out about a change only when it next rebuilds.
Builds each consumer against the calling repository's checkout and runs its
testthat suite.

It is deliberately the cheap version of a reverse-dependency check: one job
per consumer, on Ubuntu and one R version, in parallel, running
`tests/testthat.R` against the installed consumer and nothing else `R CMD
check` does. What breaks a consumer of compiled code shows up there — it stops
compiling, or its tests fail — and a CRAN NOTE in someone else's package is
not something your pull request can fix.

```yaml
jobs:
  revdep:
    uses: pedrobtz/r-actions/.github/workflows/revdep.yml@v1
```

It reads the consumers from `tools/revdep/consumers.txt`, one per line: a
GitHub repository, then optionally the ref to test.

```
# tools/revdep/consumers.txt
pedrobtz/zubin    main
pedrobtz/zutoml
```

Optional inputs:

```yaml
    with:
      consumers-file: tools/revdep/consumers.txt   # default
      consumers: |                                 # inline; overrides the file
        pedrobtz/zubin main
      r-version: release                           # default
```

The consumer's dependencies are installed from its own `DESCRIPTION`,
`Remotes` included, so a consumer that is not on CRAN, or depends on packages
that are not, works as it does in its own CI; the package under test is then
installed over whatever copy that brought in. The consumer repositories must
be public.

**On a pull request, a failure is retried against the base branch.** The job
fails only if the consumer passes there; if it fails on both, the consumer was
already broken, and the job warns instead. Failing every pull request until
someone else fixes their package would teach people to ignore the job. On a
schedule or a manual run there is no base to compare with, and any failure
fails.

**Trigger it narrowly.** The example runs on pull requests that change
`inst/include/**`, the consumer list or the workflow itself, weekly, and on
demand; a pull request that changes documentation or R code that no consumer
compiles does not start it. The weekly run covers the other direction, a
consumer whose own default branch moved on. There is no
[documentation-only gate](#documentation-only-changes): the caller's `paths`
already does that job, more precisely.

### `valgrind.yml` — Valgrind

Runs `R CMD check --use-valgrind` under R-release, then **scans the check
output and fails on a finding**. Catches heap errors and memory leaks, and is
the check CRAN runs on their valgrind machine. Slower than the sanitizers job,
and skipped under `profile: quick`; see [Quick by default, full on demand](#quick-by-default-full-on-demand).

```yaml
jobs:
  valgrind:
    uses: pedrobtz/r-actions/.github/workflows/valgrind.yml@v1
    with:
      timeout-minutes: 60     # default
      allowed-warnings: |     # default empty; as in r-cmd-check.yml
        compiled code
```

The scan is not optional extra credit. `R CMD check` does not fail on a
valgrind finding: valgrind writes to the `.Rout` files, check reads them for R
errors only, and the job goes green with `definitely lost` in a log nobody
opens. Valgrind writes into the same `.Rout` files as R, so grepping the output
is the only way, and it is what R-hub's own container scripts do.
When the job fails, the whole check directory is uploaded as an artifact.

On a pull request the tests run under `pr-test-minutes` (5): R CMD check runs
with `--no-tests`, still building the package and running the examples and
vignettes under valgrind, and the testthat files then run one after another
in a single valgrind process until the budget is spent; see
[Pull-request budgets](#pull-request-budgets). `env` passes `NAME=VALUE`
lines to the check and the tests, as sanitizers.yml's does
([#75](https://github.com/pedrobtz/r-actions/issues/75)).

The job sets `CLI_NO_THREAD=true`. cli, which testthat loads, otherwise starts
a thread that is still alive when R exits, and valgrind reports its
thread-local storage as `possibly lost` in a package that uses no threads
([#74](https://github.com/pedrobtz/r-actions/issues/74)). A suppression for
that is no longer needed. A thread your own package leaves running is still
reported.

`allowed-warnings` is [r-cmd-check.yml's](#allowed-warnings--one-warning-excused-the-rest-still-fatal):
the check warnings that are not to fail the job, one per line. With a list,
`error_on` drops to `"error"` and a step re-reads `check/*.Rcheck/00check.log`
and fails on any warning not listed. The valgrind scan is separate and
unchanged.

### `lto.yml` — Link-Time Optimization

Compiles the package with `-flto` under R-release so the toolchain cross-checks
declarations against definitions across all translation units. Catches function
signature mismatches between C/C++ files that ordinary checks miss. Mirrors
CRAN's "Additional issues: LTO" flavor.

```yaml
jobs:
  lto:
    uses: pedrobtz/r-actions/.github/workflows/lto.yml@v1
    with:
      allowed-warnings: |     # default empty; as in r-cmd-check.yml
        compiled code
```

`allowed-warnings` is [r-cmd-check.yml's](#allowed-warnings--one-warning-excused-the-rest-still-fatal):
the check warnings that are not to fail the job, one per line. With a list,
`error_on` drops to `"error"` and a step re-reads `check/*.Rcheck/00check.log`
and fails on any warning not listed. Never list `whether package can be
installed`: an LTO mismatch is a compiler warning, and that is where the check
reports it.

`env` passes `NAME=VALUE` lines to the build and the check, as sanitizers.yml's
does. R CMD INSTALL runs make serially, so a package with a large amount of
compiled code builds in parallel with `MAKEFLAGS=-j4` (GitHub's Linux runners
have four cores); zusmt's lto took 11.2 minutes without it
([#179](https://github.com/pedrobtz/r-actions/issues/179)).

```yaml
    with:
      env: |                  # default empty
        MAKEFLAGS=-j4
```

### `gctorture.yml` — GC Torture

Runs the test suite under R-release with `gctorture2()`, forcing a garbage
collection every `step` allocations (100 by default; 20, R's own
recommendation, before 2026-12-03). Any unprotected `SEXP` that lives across
an allocating call will corrupt memory and surface as a test failure or
crash. Runtime complement to the static `rchk` job.

```yaml
jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
```

`test_local()` loads the package with pkgload, which compiles `src/` — so a
package wrapping a Rust crate needs `rust: true` here too, and `env` for
anything its `configure` reads:

```yaml
jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
    with:
      rust: true
      env: |
        NOT_CRAN=true
```

**Raise `step` before you raise the timeout.** Cost scales as roughly
`1/step`, and the measurements are not close — on a package with a
3,000-assertion suite, one test file took 97s at step 20, 11s at 100 and 2.6s
at 500, and its whole suite took 88 to 107 minutes at 20. That is why the
default is 100 (since 2026-12-03; it was 20), where the same suite took
18m38s. Raise it further if 100 is still too slow:

```yaml
jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
    with:
      step: 300
```

Or lower it for a one-off run at the most sensitive setting, R's own
recommendation, `step: 20`.

What a larger step gives up is sensitivity, not coverage: every path still
runs, and a suite of any size still forces many thousands of collections. An
unprotected `SEXP` is caught when a collection lands while it is live, so a
larger step widens the window it can hide in. Prefer a wider step over not
running this job at all.

Or keep 100 and pay for it only on a schedule or a dispatch, not on every push.
`profile: quick` runs at `quick-step` (500 by default) instead of `step`, so
pull requests and main get the wide step and the full runs the sensitive one; see [Quick by default, full on demand](#quick-by-default-full-on-demand).

Most of that cost is not your package. `expect_*()` allocates heavily —
comparison, condition objects, srcrefs — so on the measurement above, 40 raw
parse-and-emit cycles cost 2.6s at step 20 while 44 assertions cost 97s. Which
is also why gating a few slow tests moves the total far less than `step` does.

The job times out after 120 minutes by default; raise it with the
`timeout-minutes` input:

```yaml
jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
    with:
      timeout-minutes: 240
```

A job that reaches `timeout-minutes` is *cancelled*, not failed. Its check
turns grey, like a run a newer push superseded, and reads as noise.
`test-timeout-minutes` gives the test run a budget of its own, below the job
timeout. Past it the run is stopped and the job fails with an error that says
so. 0, the default, sets no budget.

`min-tests` fails the job when fewer tests ran, skipped ones not counted, so
that a skip condition gone wrong does not leave a green run that tortured
nothing. Every run prints its number; 0, the default, sets no floor. With
`shards`, each job must run its share.

Prefer gating the heavy tests instead, where you can. `testthat::test_local()`
sets `NOT_CRAN`, so anything behind `skip_on_cran()` *will* run here — and
tests that check limits (row counts, column caps, file sizes) rather than
memory safety cost this job a great deal and tell it nothing.

#### Splitting a long run

Where step 100 takes an hour or more, `shards` splits it over that many jobs,
up to 16:

```yaml
jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
    with:
      profile: auto
      shards: 8
```

Each job keeps every n-th `test_that()` call, counted over the whole suite,
with all the other code of its files, and every test runs in exactly one job.
A file is not the unit, because one long file would then set the time. So a
test must not rely on another test of its file having run before it; a suite
that passes with `shuffle = TRUE` is fine. Only runs at `step` are split: a pull
request stays one job named `gctorture`. Each job installs and compiles for
itself, and takes one of the account's runners, so split no further than you
need.

#### Wide on pull requests, step 100 on a schedule

Step 100 on every merge is still the slowest job each time. Another
split runs a wide step under a short budget on every pull request and push,
and step 100 on a schedule, or by hand before a release.
[`examples/gctorture.yml`](examples/gctorture.yml) does that with
`profile: auto`: a pull request, `full-ci` included, runs `quick-step` under
`pr-test-timeout-minutes` (10), and `schedule` and `workflow_dispatch` run
`step`, the schedule once a week. Until v1.59.0
`auto` meant step 100 on a `full-ci` pull request, and the example carried a
hand-written profile expression to avoid it; that expression still works.

`gh workflow run gctorture.yml --ref <branch>` runs step 100 on a branch:
before a release, and before merging a change to `PROTECT`s or finalizers.
A scheduled failure notifies only whoever last edited the `cron` line, and
GitHub disables schedules after 60 days without repository activity. So the
example's `report` job keeps one issue, labelled `gctorture`, open while the
scheduled run is red, and closes it on the next green run. It is the only job
there with a write scope, `issues: write`.

### `threadcheck.yml` — R API calls from worker threads

Runs the test suite under an R-devel built with `-DTHREADCHECK`, the
`RDthreadcheck` build in [wch1/r-debug](https://github.com/wch/r-debug). That
R remembers its main thread, and ends the process with
`Wrong thread calling '...'` when another thread runs the garbage collector,
`PROTECT` or `UNPROTECT`, or `R_PreserveObject()` or `R_ReleaseObject()`. An
allocation from a worker thread is caught only when it starts a collection,
which in a test suite of any size it eventually does. It is for packages that
run C on several threads, usually with OpenMP, where such a call corrupts R
only under load and no other check here sees it.

```yaml
jobs:
  threadcheck:
    uses: pedrobtz/r-actions/.github/workflows/threadcheck.yml@v1
```

Before the tests, the job calls `PROTECT` from a worker thread on purpose,
and fails unless R stops it. So a green run means the trap was armed, not
that the front end was an ordinary R.

**It sees only code that runs on a worker thread.** A package that runs
small inputs on one thread needs tests that cross its threshold, or a way to
lower it, and a test environment that allows more than one thread. Pass any
variables that switch those on through `env`.

CRAN runs no such check, and neither ThreadSanitizer nor this replaces
designing the parallel part without the R API. It is cheap insurance for a
package that already does: about the cost of pulling the image and building
the dependencies.

The image is about 2.4 GB and is rebuilt by hand, so its R-devel can be old.
`image` and `r` select another image and front end with the same layout. Its
packages are old too. One that misses a version bound in `DESCRIPTION` is
installed again, and the job fails by name if it still misses it.

### `rchk.yml` — rchk static analysis

Runs [Tomas Kalibera's rchk](https://github.com/kalibera/rchk) static analyzer
inside Docker against the package's source tarball, in R-hub's image
[`ghcr.io/r-hub/containers/rchk:latest`](https://github.com/r-hub/containers),
which is rebuilt daily on current R-devel with rchk's maintained line (LLVM 21,
Ubuntu 26.04). `kalibera/rchk:latest`, used until 2026-11, was last built on
2026-01-09 and could not compile packages linking cpp11 0.5.5, so it analysed
nothing for them (pedrobtz/packages#219). The job records the image's digest and
its R-devel revision in the summary, and fails if rchk analysed nothing, rather
than reading an empty result as no findings. `image:` points it at another
image that runs `r-check` on the tarballs in `/check`. Proves PROTECT-stack
correctness (unprotected SEXPs, imbalanced PROTECT/UNPROTECT) that neither
`R CMD check` nor the sanitizers detect. The job is informational: findings are
uploaded as an artifact rather than hard-failing the build, because rchk can
report false positives that need human judgement.

```yaml
jobs:
  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
```

Once a package is at zero findings the calculation reverses — the next one is
a regression, and a warning nobody opens is not how you want to hear about it:

```yaml
jobs:
  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
    with:
      fail-on-findings: true
```

`env` passes `NAME=VALUE` lines into the rchk container, through
`docker run --env-file`, so they reach the dependency installs, the bitcode
build and rchk itself. The image builds serially, and zusmt's run took 13 of
its 14.2 minutes building OpenSMT and CaDiCaL on one core; `MAKEFLAGS=-j4` uses
all four of a GitHub runner's cores
([#179](https://github.com/pedrobtz/r-actions/issues/179)).

```yaml
    with:
      env: |                  # default empty
        MAKEFLAGS=-j4
```

#### A baseline, so the gate survives its first false positive

`fail-on-findings` alone is a boolean, and a boolean has one bad day in it.
The first time rchk reports a false positive against a package that has
already turned the gate on, the choices are to leave CI red on something that
is not a bug, or to set `fail-on-findings: false` and lose the gate entirely —
including for the real regression next month. The second is what actually
happens, because a red check everyone knows is wrong gets routed around within
a day.

`baseline` is a checked-in file of accepted findings. With
`fail-on-findings: true`, the job then fails only on findings that are *not*
in it — the same shape, and the same reason, as `valgrind.yml`'s
`suppressions`. Without the gate it only filters what is reported, and the
job warns that it cannot fail.

```yaml
jobs:
  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
    with:
      fail-on-findings: true
      baseline: tools/rchk.baseline
```

One finding per line, three tab-separated fields — tag, function, file — with
`#` comments ignored. A comment starts a line or follows whitespace; a `#`
inside a name, as in a C++ lambda's `{lambda()#1}`, is part of the key, and a
function name may contain spaces:

```
# upstream false positive: v is protected by the caller
UP	cyaml_parse_document	src/zuyaml_parse.c
```

You do not have to write these by hand. When the job finds something unlisted
it prints the exact lines to add.

The key is deliberately **not** the line number, the message, or the path rchk
actually prints. Line numbers move with any edit above them, and rchk builds
the package in a directory with a random name — its own README shows
`/rchk/trunk/packages/build/IsnsJjDm/jpeg/src/read.c` — so a baseline keyed on
what rchk prints would match nothing on the next run and look exactly like a
package that had fixed everything. Paths are cut back to `src/…` first. The
cost is that two findings of the same tag in one function collapse to one
entry; that is the trade, and it is the right way round.

A baseline entry that **stops reproducing** is also an error. Without that the
file only ever grows: entries accumulate, nobody removes them, and eventually
one suppresses a real finding it happens to match. Making a disappeared entry
fail means fixing the code forces you to delete its line, so the file shrinks
over time instead.

#### `github-packages` — a dependency that is not on CRAN yet

The rchk image installs a package's dependencies itself, from CRAN and
Bioconductor only; a `Remotes:` field means nothing to it. A package that
`LinkingTo`s a sibling's headers before that sibling reaches CRAN therefore
cannot be analysed at all: the install fails inside the image and nothing is
checked. Name the repositories, and the job fetches each, builds it, and
installs it with the image's own R into the library rchk looks in first:

```yaml
jobs:
  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
    with:
      fail-on-findings: true
      github-packages: |
        pedrobtz/zufast
```

One `owner/repo` a line, each optionally `@ref` (a branch, a tag or a
commit), installed in the order given. Drop the entry once the dependency is
on CRAN.

#### `system-packages` — a system library the package links

The image has R and rchk's toolchain, and none of the `-dev` packages a
`configure` script looks for. A package that links a system library therefore
fails its own configure inside the image, and nothing is analysed — the job
says so and fails, rather than reporting a clean run. Name the apt packages,
and the job builds a local image on the rchk `image` with them
installed, which every run in the job then uses (the `github-packages` install
included):

```yaml
jobs:
  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
    with:
      system-packages: libgmp-dev
```

Names are separated by spaces or newlines; `#` starts a comment. The image is
Ubuntu, so these are Ubuntu's package names — the same ones a runner's
`apt-get install` takes. It compiles with clang and `-stdlib=libc++`, so a C++
library built against libstdc++ will link only if the package uses no symbol
that depends on that ABI.

#### `exclude-objects` — a vendored library too big to analyse

rchk analyses the bitcode of the whole shared object, so a vendored library
compiled into the package is analysed along with the package's own code. One
big enough can exhaust the runner's memory: the analysis is killed with exit
137, and the job fails as having analysed nothing (#145, mdbx's 40k-line
libmdbx amalgamation under the R-hub image's LLVM 21). Name the objects to
leave out, as shell patterns matched against their path under `src/` (`*`
also matches `/`), and the shared object's bitcode is linked from the rest:

```yaml
jobs:
  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1
    with:
      exclude-objects: |
        vendor/*
```

What is lost is any path from the package's code through an excluded
function and back into R, because rchk then sees the excluded function as an
external with no body. Exclude only code that makes no R API call. Each
pattern must match at least one object and at least one object must remain,
or the job fails; the log lists every object it excluded.

### `platforms.yml` — a package's own checks, one job per OS

A package's local workflows tend to add a macOS job and a Windows job each:
a C core suite, a network slice, a fuzz-corpus replay, an ABI probe. Each is a
runner, and macOS runners are the scarce kind: a free account runs about five
at once, so a few open pull requests with eight macOS jobs apiece queue behind
one another, and some end in "The job was not acquired by Runner of type
hosted". Most of those jobs take a minute or two.

`platforms.yml` runs them as the steps of **one job per OS**. The checks stay
the package's: it writes `tools/ci/platform.sh`, which runs once per runner as
`bash tools/ci/platform.sh <os>` (`macos`, `windows` or `ubuntu`) with
`R_ACTIONS_PROFILE` set to `quick` or `full`. A script keeps its slow extras
for `full`, which `profile: auto` gives a manual dispatch, a schedule and a
`full-ci` pull request.

```bash
#!/bin/sh
# tools/ci/platform.sh: every per-OS check, in order; set -e names the one that failed.
set -eu
os=$1
cc=cc; [ "$os" = windows ] && cc="$(R CMD config CC)"
make -C ctest strict CC="$cc"
[ "$os" = windows ] || make -C ctest asan
if [ "$R_ACTIONS_PROFILE" = full ]; then
  make -C fuzz replay-run CC="$cc"
fi
```

```yaml
jobs:
  platforms:
    uses: pedrobtz/r-actions/.github/workflows/platforms.yml@v1
    with:
      profile: auto
```

Inputs: `script` (default `tools/ci/platform.sh`), `os` (a JSON array of
runner labels, default macOS and Windows), `setup-r` (default true, which on
Windows is also what puts Rtools on the PATH), `r-dependencies`,
`python-version`, `timeout-minutes`, `profile`, `skip-docs-only` and
`skip-r-only` (see [R-only changes](#r-only-changes)). The
whole example is [`examples/platforms.yml`](examples/platforms.yml).

The portfolio's rule (`packages/claude/shared/ci.md`): a package's own per-OS
checks go through this workflow, so a pull request runs at most one macOS and
one Windows job beyond r-cmd-check's.

### `exchange.yml` — written on one platform, read on every other

A package that writes files promises that what one machine wrote, another
reads. Each leg of a check matrix reads only its own files, so a 32-bit
`long`, a byte order, an encoding or a newer R's serialization header passes
on every leg and fails between two.

Here each leg (a system and an R version) writes its files, and then each leg
reads everybody's. The package supplies one R script, run from its root with
the package installed:

```r
# tools/exchange.R
args <- commandArgs(trailingOnly = TRUE)
values <- list(numbers = c(0.1, NA, NaN), text = c("caf\u00e9", NA))

if (args[[1]] == "write") {
  for (n in names(values)) mypkg::write_it(values[[n]], file.path(args[[2]], n))
} else {
  for (dir in args[-1]) for (n in names(values)) {
    stopifnot(identical(mypkg::read_it(file.path(dir, n)), values[[n]]))
  }
}
```

```yaml
jobs:
  exchange:
    uses: pedrobtz/r-actions/.github/workflows/exchange.yml@v1
    with:
      profile: auto
```

Each directory is named after its leg (`exchange-windows-latest-release`), so
a failure says who wrote the file. A leg that wrote nothing, or whose files
did not arrive, fails the jobs that should have read them.

Every leg takes two jobs. The default `legs` are R release on Linux, macOS and
Windows, and `oldrel-4` on Linux; `quick-legs`, for `profile: quick`, are
Windows and the old R. Set the old version to the oldest one DESCRIPTION
allows. Other inputs: `script` (default `tools/exchange.R`), `extra-packages`
(only hard dependencies are installed otherwise), `working-directory`,
`timeout-minutes` and `skip-docs-only`. Call it once per run, since a second
call would use the same artifact names. The whole example is
[`examples/exchange.yml`](examples/exchange.yml).

### `fuzz.yml` — coverage-guided fuzzing

Random fuzzing and coverage-guided fuzzing are not the same tool. A loop that
generates random bytes and truncations finds shallow crashes and then nothing
else: it has no idea whether an input reached new code, so it re-explores the
same entry branches forever. libFuzzer instruments the binary, keeps a corpus,
and mutates toward uncovered edges — for a parser that is several orders of
magnitude of difference, and it compounds across runs because the corpus
persists.

The harness is package-specific, so this workflow builds and runs one you
supply. It compiles your C **directly, without R**, which is the whole source
of the speed — and also the one place in this repository where ASan works
without argument, since the code links into a real executable rather than
being `dlopen`'d into an uninstrumented R.

```yaml
jobs:
  fuzz:
    uses: pedrobtz/r-actions/.github/workflows/fuzz.yml@v1
    with:
      harness: tools/fuzz/harness.c
      exclude-sources: |
        src/init.c
        src/zuyaml_*.c
      seed-corpus: tests/yaml-test-suite
      dictionary: tools/fuzz/yaml.dict
      max-total-time: 120
```

The harness is the usual libFuzzer entry point:

```c
int LLVMFuzzerTestOneInput(const uint8_t *data, size_t size);
```

**`exclude-sources` is the input you will actually need.** A package's `src/`
mixes the library being fuzzed with the files that talk to R's C API, and
those neither compile without R's headers nor belong in a fuzz target. The job
verifies the built binary really exports `LLVMFuzzerTestOneInput`, for the
same reason the sanitizer jobs verify their instrumentation: a target built
without the harness runs, exits cleanly, and looks exactly like a campaign
that found nothing.

Seeds and a dictionary are what separate a fuzzer that spends its budget
rediscovering the file format from one that starts inside it — a conformance
suite the package already fetches for its tests is usually the best corpus
available. The corpus is cached between runs, so short PR runs and a long
scheduled one accumulate into one campaign. The job's default
`timeout-minutes` of 75 fits up to an hour of fuzzing. A longer run needs it
raised, ten minutes beyond `max-total-time`, or the job fails before it starts
rather than being cancelled mid-run.

```yaml
      max-total-time: ${{ github.event_name == 'schedule' && 7200 || 300 }}
      timeout-minutes: ${{ github.event_name == 'schedule' && 130 || 30 }}
```

How often to schedule the long run depends on how much code is fuzzed and how
often it changes. Every pull request already gets a short run, so a small or
vendored target whose code rarely changes gets little from re-fuzzing often. A
weekly run is enough, for a large parser under active work too.

A finding fails the job, and the input that caused it is uploaded as an
artifact so it can be replayed. That includes UBSan reports, which by default
print and let the run carry on: the job sets `UBSAN_OPTIONS=halt_on_error=1`,
so each one ends the run with a crash file. It also sets
`ASAN_OPTIONS=max_malloc_fill_size=1073741824:detect_stack_use_after_return=1`,
so ASan fills every byte of a new allocation rather than the first 4KiB, and
catches pointers into frames that have returned. Replay a finding locally with
the same two variables, or it may not reproduce.

#### Findings from a scheduled run become issues

A scheduled run that fails notifies only whoever last edited its cron line,
and a fuzzer that is red every night is soon one nobody reads. The workflow
exposes what it found as outputs (`finding`, a one-line name; `finding-key`,
the same with line numbers and counts taken out; and `report`, Markdown with
the sanitizer's report, the build and replay commands, and the crashing input
in base64 when it is 4 KiB or less, since the artifact expires in 7 days).
[`report.yml`](.github/workflows/report.yml) files them, as a second job the
caller grants `issues: write`:

```yaml
  report:
    needs: fuzz
    if: ${{ always() && github.event_name == 'schedule' && needs.fuzz.result != 'skipped' }}
    permissions:
      issues: write
    uses: pedrobtz/r-actions/.github/workflows/report.yml@v1
    with:
      name: fuzz
      result: ${{ needs.fuzz.result }}
      finding: ${{ needs.fuzz.outputs.finding }}
      key: ${{ needs.fuzz.outputs.finding-key }}
      details: ${{ needs.fuzz.outputs.report }}
```

Each distinct finding gets one issue, labelled `fuzz`. The same finding found
again gets a comment, even after an edit moved its line. A finding's issue
that was closed is reopened if it comes back, unless it was closed as not
planned. A green run closes nothing, because it does not prove the fuzzer
would not find the bug again. A run that fails without a finding (a build
error, say) gets one issue of its own, which the next green run closes.

The reporting is a separate workflow because it writes issues: asking for
`issues: write` inside `fuzz.yml` would fail at startup for every caller that
does not grant it. `report.yml` works the same way for any scheduled check,
with `finding` left empty.

#### Keep going: every distinct finding of a long run

By default the fuzzer stops at its first crash. That is right for a pull
request, which wants a fast and unambiguous red, and wrong for a long
scheduled run: a parser with many independent bugs then surfaces one a night.
`keep-going: true` runs libFuzzer in fork mode (`-fork=N` with
`-ignore_crashes`, `-ignore_ooms` and `-ignore_timeouts`), so a crash replaces
its worker instead of ending the run, and every crashing input is saved. A
triage step then replays each saved input, drops the ones that do not
reproduce, and groups the rest by the same `finding-key` the single-finding
mode computes, so an issue filed in one mode is matched in the other.

The job summary gets a table, one row per distinct finding, most frequent
first, with how many inputs reproduce it and the smallest of them. The
`findings` output carries the same as JSON, each with the Markdown `report`
would have; `finding`, `finding-key` and `report` describe the most frequent
group. `report.yml` takes the list as `findings` and keeps one issue per
entry, exactly as for a single finding, opening at most `max-new` (default 5)
new issues a run, so that a first long run on a fresh parser does not open
dozens at once. The rest are filed by later runs, once the first have issues.

```yaml
  fuzz:
    uses: pedrobtz/r-actions/.github/workflows/fuzz.yml@v1
    with:
      harness: tools/fuzz/harness.c
      max-total-time: ${{ github.event_name == 'schedule' && 1800 || 120 }}
      keep-going: ${{ github.event_name == 'schedule' || github.event_name == 'workflow_dispatch' }}

  report:
    # ... as above, plus:
    with:
      findings: ${{ needs.fuzz.outputs.findings }}
```

Grouping is by the sanitizer's SUMMARY: the error kind and the frame it
names, with line numbers, counts, directories and an interceptor frame's
build offset and BuildId taken out. It can merge two bugs that fail in the
same function and split one bug that fails in two; the table shows each
group's inputs, so a split or a merge is visible there. Out-of-memory inputs
and timeouts are reproduced and listed like crashes. Fixing one bug often
makes another reachable, so even a run that reports everything is a round,
not the last one: data.sketches' 2026-11 hardening took four long runs, with
coverage rising from 3,414 to 4,228 edges and about 20, 12, 3 and then no
distinct findings.

`embed-r: true` builds the target against an embedded R, for a harness whose
code under test calls R's API (serialization hooks, SEXP glue): R is installed,
the target is compiled with `R CMD config --cppflags` and linked to libR alone, and
it runs with `-detect_leaks=0`, since R's heap outlives each input by design.
The harness starts R once in `LLVMFuzzerInitialize()` (`Rf_initEmbeddedR()`,
with `R_SignalHandlers = 0` and the C stack check off, because libFuzzer and
ASan own both) and runs each input under `R_ToplevelExec()`, so an R error is
a reported failure rather than a jump to R's top level. zubin's
`tools/fuzz/rfuzz.c` is a worked example.

`github-packages` checks out other repositories the target compiles against,
at `.github-packages/<repo>`, for headers that come from a package not on CRAN
(or that only `LinkingTo` would otherwise provide):

```yaml
    with:
      harness: tools/fuzz/fuzz_layout.c
      sources: tools/fuzz/support.c
      github-packages: pedrobtz/zufast
      cflags: -g -O1 -fno-omit-frame-pointer -Iinst/include -I.github-packages/zufast/inst/include
```

#### A library with a build system of its own

The target is one clang command: the harness and `sources`. A package that
wraps a library built some other way, such as Vectorscan's `libhs` (C++,
about 300 files, cmake and Boost), cannot fit there. Three inputs, all empty
by default, let it in:

- `pre-build` is a bash command run in the checkout before each build of the
  target: once before the fuzz build, and once again before the coverage
  build that [Fuzz reach](#fuzz-reach) makes. It sees `FUZZ_CC` and
  `FUZZ_CXX` (clang and clang++), `FUZZ_CFLAGS` and `FUZZ_CXXFLAGS`, and
  `FUZZ_OUT`, an empty directory of its own for each build.
- `link-flags` is appended to the link after the harness and the sources:
  the archives `pre-build` made, and what they need. `$FUZZ_OUT` (or
  `${FUZZ_OUT}`) in it is that build's directory. Nothing else is expanded.
- `reach-sources` names the files the reach table counts, in place of
  `sources`. It takes globs, one or more a line, with `**` for any depth.
  Each glob must match a file.

For the fuzz build the flags are `cflags` plus the `sanitizers` list, with
`fuzzer` replaced by `fuzzer-no-link`. For the reach build they are `cflags`
plus `-fsanitize=fuzzer-no-link -fprofile-instr-generate
-fcoverage-mapping`. Build the library with them. A library compiled with
other flags still links and fuzzes, but ASan and UBSan see nothing inside
it and reach counts none of it. With `link-flags` set, `sources` may be empty
(`sources: ""`) when the harness calls the library directly.

```yaml
    with:
      harness: tools/fuzz/scan.cpp
      sources: ""
      pre-build: |
        sudo apt-get install -y -q libboost-dev ragel
        cmake -S src/vectorscan -B "$FUZZ_OUT" \
          -DCMAKE_BUILD_TYPE=RelWithDebInfo \
          -DCMAKE_C_COMPILER="$FUZZ_CC" -DCMAKE_CXX_COMPILER="$FUZZ_CXX" \
          -DCMAKE_C_FLAGS="$FUZZ_CFLAGS" -DCMAKE_CXX_FLAGS="$FUZZ_CXXFLAGS" \
          -DBUILD_STATIC_LIBS=ON -DFAT_RUNTIME=OFF
        cmake --build "$FUZZ_OUT" --target hs -j "$(nproc)"
      link-flags: $FUZZ_OUT/lib/libhs.a -lstdc++ -lm
      cflags: -g -O1 -fno-omit-frame-pointer -Isrc/vectorscan/src
      reach-sources: |
        src/vectorscan/src/**/*.c
        src/vectorscan/src/**/*.cpp
```

The cmake options above are illustrative. The library is built twice per
run, once instrumented for fuzzing and once for coverage, and reach runs only
after a green fuzz run. Nothing about either build is cached. The corpus
cache holds inputs, which stay valid across a rebuild, so its key needs none
of these inputs. `tests/check-pre-build.sh` builds a two-file C and C++
library this way, with `sources` empty: ASan reports the library's own heap
overflow, and the reach table counts the library's files and not the
harness.

#### Fuzz reach

A green run proves no input crashed. It cannot say which code no input ever
entered. After a green run, the job therefore builds the same sources for
coverage, replays the corpus once, and reports on `sources` alone, or on
`reach-sources` when that is set:

- a per-file table of lines, branch outcomes and functions reached;
- the functions no input enters;
- the conditions inputs only ever take one way;
- the lines no input reaches.

The table and the function list go to the job summary. All four go to the
log and to the `fuzz-reach` artifact. `reach-floor` fails the run when the
corpus reaches less than that percentage of the lines; it is 0, report only,
by default. Set it a little under the figure you see, so that a harness
change which stops reaching code goes red.

### `alloc-failure.yml` — does the OOM path work?

Allocation failure is the least-tested path in any C library, because nothing
in an ordinary test run ever makes `malloc` fail. The handling exists — the
parser returns an error code, the R layer unwinds, frees the stream and raises
a condition — and it is almost certainly executed zero times by your suite.

Nothing else here reaches it. ASan and valgrind check what happens to memory
that *was* allocated. `gctorture.yml` forces collections, not failures.
`rchk.yml` reasons about PROTECT, not about a NULL return.

This job `LD_PRELOAD`s a small interposer that fails the Nth allocation and
passes everything else through, then sweeps N — running your command once per
value and checking the process reports an error instead of dying.

```yaml
jobs:
  alloc-failure:
    uses: pedrobtz/r-actions/.github/workflows/alloc-failure.yml@v1
    with:
      run: Rscript tools/alloc-exercise.R
      expect-pattern: "cannot allocate|memory exhausted"
```

**It does not sweep from N=1**, and that is the detail that makes the results
mean anything. Measured on a trivial C program: 193 of its 197 allocations
happen before `main` runs at all, in the runtime's own startup. Failing those
kills the process every time for reasons that have nothing to do with your
code, and a sweep from 1 would bury the one real finding under a wall of them.
So `baseline-run` starts the same interpreter and does nothing, to establish
the floor, and the sweep covers the gap between that and what the workload
actually allocates. In testing, sweeping above the floor isolated the one
genuinely unhandled allocation exactly.

The shell that starts `run` is neither counted nor failed, so a small C driver
that allocates nothing at startup needs no artificial floor. Any other program
in the command is counted, and the last one to exit writes the figure, so end
`run` with the driver itself rather than with `make`.

An exit status of 128+n is death by signal n — the allocation failed, nothing
handled it, and the process died rather than returning an error. That is the
finding. An ordinary non-zero exit is the *opposite*: the error was raised and
propagated, which is what should happen.

`expect-pattern` is what turns "did not crash" into "behaved": a run that
fails because of the injected allocation must fail with the condition the
package is supposed to raise. It is empty by default, because the right
pattern is package-specific. It is checked only on runs that exit non-zero —
one allocation is failed per run and R retries after a GC, so a clean exit
usually means the failure was absorbed. A package that swallows the failure
and returns a truncated document still exits 0; have `run` check its result
(`stopifnot(...)`) to catch that.

Keep `run` small — it runs once per allocation in the sweep, so this belongs
on a schedule. `max-allocations` caps the sweep.

**Show that the sweep reached your code.** Most allocation positions in an R
workload belong to R, so "every failure was handled" can be true of a sweep
that never touched the package. `target-pattern` counts the runs whose output
matches the error your own allocation failures produce, and reports it;
`min-target-hits` makes too few a failure:

```yaml
      target-pattern: "ZUC_ERR_MEMORY"
      min-target-hits: 1
```

Put everything that is not the workload — attaching the package, reading
metadata, building inputs — in `baseline-run` as well as in `run`, so it sits
under the floor, and consider `R_ENABLE_JIT=0` in both. A failed allocation
inside R's byte-code compiler or its regex engine can crash R itself, which
is a finding about R rather than about your package.
`ignore-crash-pattern` lists a crash apart instead of failing on it, when its
output matches. Use it for the interpreter's own crashes. R's TRE regex
compiler and `gzfile()` segfault on a failed allocation, under `grepl()`,
`sub()` and `strsplit()`, and a sweep over any R workload finds them. Match
on the top R frame, so that a crash under `.Call()` into the package still
fails:

```yaml
      ignore-crash-pattern: "^ 1: (grepl?|sub|gsub|strsplit|gzfile)\\("
```

Setting `R_ENABLE_JIT=0` in `run` and `baseline-run` keeps the byte
compiler's regex calls out of the sweep too.

**Leave alone the code that cannot survive a failed allocation.** Some
callers of `malloc` cannot be made to handle a NULL, by any change a CRAN
package can make: gfortran's compiled code does not check `malloc` for
automatic arrays and temporaries, and libgfortran calls `exit()` when an
allocation fails. A package that vendors Fortran sweeps straight into them,
and every such position is a finding nobody can fix. `exempt-callers` takes
them out of the sweep:

```yaml
      exempt-callers: "zuprima.so|libgfortran"
```

It is a list of substrings separated by `|`, each matched literally against
the path of the object that called the allocator: the object holding the
return address of the call to `malloc`, `calloc` or `realloc`, with the path
`dladdr()` reports for it — a shared object's as the dynamic loader loaded it,
such as `/usr/lib/x86_64-linux-gnu/libgfortran.so.5` or
`.../Library/zuprima/libs/zuprima.so`, and for the program itself the name it
was started by (`argv[0]`). An allocation whose caller matches is neither
counted nor failed, in the baseline as in the workload and every swept run,
so the floor, the total and position N all leave out the same allocations.
Everything else is swept as before: R's allocations, and the package's C
that calls R's allocators or calls `malloc` from an object that does not
match.

- The match is against the whole path, so name a file, not a directory:
  `zuprima` alone also matches a checkout under `.../zuprima/`.
- The caller is the immediate one. libgfortran's own allocations are made
  from libgfortran, so `libgfortran` covers them; an allocation made *through*
  another library is that library's — libc's `strdup()` called from an exempt
  object is libc's, and still swept. A wrapper that tail-calls `malloc` hands
  its caller's return address on, so the allocation is its caller's.
- Everything in a matching object is exempt. zuprima links PRIMA's Fortran
  and its own C into one `zuprima.so`, so `zuprima.so` exempts both. What
  that C allocates through R's allocators is libR's, and still swept.
- At most 16 substrings and 1023 characters, with no whitespace; the job fails
  on any other list, and when the workload exempted nothing, which is a
  pattern that matches no object that allocates.

The summary reports how many allocations were exempt. Measured on zuprima's
trampoline sweep (pedrobtz/zuprima#19), with the list above: a floor of
22,072, the workload's counted allocations down from 27,457 to 4,644, and all
1000 swept positions handled. Empty by default: every allocation is counted
and can be failed.

### `arch.yml` — architectures the check matrix never reaches

`r-cmd-check.yml` covers CRAN's compilers well and its architectures barely at
all: everything there is x86_64 glibc. C code has portability bugs the
compiler cannot see, and they surface as arithmetic that is correct on exactly
one target.

| leg | why |
|:--|:--|
| **32-bit** (opt-in) | `size_t` narrows to 32 bits and pointers halve. Every size and depth bound is arithmetic that behaves differently, and a limit computed as a product can overflow here while being nowhere near the limit on 64-bit. |
| **musl** (default) | A different libc, and the differences bite C parsers specifically: much smaller default thread stack, stricter `printf` on some conversions, no glibc extensions. |

```yaml
on:
  schedule:
    - cron: "0 5 * * 2"

jobs:
  arch:
    uses: pedrobtz/r-actions/.github/workflows/arch.yml@v1
```

**The default is musl alone.** 32-bit was a default leg until v1.46.0. From
2026-11-10 its `apt-get update` failed DNS resolution inside
`i386/debian:bookworm` on every package that ran it, while the musl leg in the
same run had network, and a leg that is always red is a leg nobody reads. A
package whose risk is 32-bit size arithmetic in C gets most of it from a
`-m32` build of its C tests, which is much faster. Add the leg back when you
want R itself at 32 bits:

```yaml
    with:
      targets: >-
        [{"name": "i386", "platform": "linux/386",
          "image": "i386/debian:bookworm",
          "setup": "apt-get update && apt-get install -y --no-install-recommends r-base-dev locales libuv1-dev && echo 'en_US.UTF-8 UTF-8' > /etc/locale.gen && locale-gen"},
         {"name": "musl", "platform": "linux/amd64",
          "image": "alpine:3.21",
          "setup": "apk add --no-cache R R-dev R-doc build-base linux-headers libuv-dev"}]
```

**None of these legs needs QEMU.** Alpine is an ordinary amd64 image, and
`linux/386` is x86 code the same CPU executes directly, so the emulation this
is assumed to require is only involved for a non-x86 target such as aarch64 —
and the workflow skips the QEMU setup for the legs that do not need it. It is
still slow enough to belong on a schedule, because these images have no binary
repository for your dependencies and anything with compiled code is built from
source inside the container.

aarch64 is deliberately *not* in the default matrix. It is worth having, and
it is also the platform much of the world now develops on, so its bugs tend to
be found already — and it is the leg that actually costs emulation. Add it
when a release is near:

```yaml
    with:
      targets: >-
        [{"name": "aarch64", "platform": "linux/arm64",
          "image": "arm64v8/debian:bookworm",
          "setup": "apt-get update && apt-get install -y --no-install-recommends r-base-dev"}]
```

Each leg prints `uname -m`, `.Machine$sizeof.pointer` and
`.Machine$integer.max` before checking anything. A 32-bit leg that quietly ran
64-bit R would pass and mean nothing — the same argument the `nold` and
`nosuggests` jobs make with their own probes.

`--as-cran` is absent on purpose: this job asks whether the code is correct on
another architecture, and policy and URL checks answer nothing new here while
adding failure modes that have nothing to do with the architecture.

**A leg that ran nothing is not green.** `R CMD check` exits non-zero only on
an ERROR, and a package whose `tests/testthat.R` guards `library(testthat)`
(as CRAN's no-Suggests check requires) skips its whole suite where testthat is
not installed — which, in these source-only images, is the default. Two inputs
close both holes:

```yaml
    with:
      error-on: warning      # fail on `Status: ... WARNING`; default `error`
      require-tests: true    # fail unless some testthat expectation passed
```

`require-tests` counts the `PASS` totals in `<pkg>.Rcheck/tests/*.Rout` and
prints them, so the log shows how much actually ran.

The defaults are meant to make both settings pass for an ordinary testthat
package with no further configuration:

* `install-dependencies` reads Depends, Imports, LinkingTo and Suggests from
  the package's `DESCRIPTION` and builds what is missing from source. It fails
  when a hard dependency did not install, and names a suggested one that did
  not.
* The default Debian setup generates `en_US.UTF-8`: `R CMD check` sets that
  locale and reports a WARNING when the image cannot honour it. A custom
  Debian target should do the same (`locales`, `locale-gen`), and can take
  testthat prebuilt from `r-cran-testthat` instead of building it.
* The default setups add the system libraries the testthat chain builds
  against: `libuv1-dev` on Debian, `libuv-dev` and `linux-headers` on Alpine.
  `fs` builds only against a system libuv and `ps` only with the kernel
  headers, and without them nothing above them builds either: pkgload,
  testthat, sass, rmarkdown.
* `check-args` passes `--ignore-vignettes`, because the tarball is built with
  `--no-build-vignettes` and checking vignettes that were never built reports
  two WARNINGs for any package that has one. `r-cmd-check.yml` is where the
  vignettes are checked.

### `cran-special.yml` — rcnst, rlibro and vnu

Three of the checks CRAN runs after acceptance and lists under "Additional
issues" on a package's check page, which nothing else here reproduces. Each is
run the way CRAN's own README for it says to run it:

| job | CRAN check | catches |
|:--|:--|:--|
| `rcnst` | [rcnst](https://raw.githubusercontent.com/kalibera/cran-checks/master/rcnst/README.txt) | `.Call` code that writes into an argument in place and so overwrites a compiler constant: afterwards a string literal in some unrelated function reads as something else |
| `rlibro` | [rlibro](https://raw.githubusercontent.com/kalibera/cran-checks/master/rlibro/README.txt) | a package that writes into its own installation directory, which works on a laptop and fails wherever the library is shared or read-only |
| `vnu` | [vnu](https://www.r-project.org/nosvn/vnu/README.txt) | invalid HTML in the reference manual, almost always from raw HTML passed through `\out{}` or `\if{html}{}` |

```yaml
jobs:
  cran-special:
    uses: pedrobtz/r-actions/.github/workflows/cran-special.yml@v1
    with:
      profile: auto
```

**Full profile only.** `profile: quick` skips all three. Each is a full
`R CMD check` run a different way, and none looks at anything a pull request's
quick set would otherwise miss for longer than one merge.

All three CRAN READMEs say their check does not false-alarm, so every job
**fails** on a finding from the first run, unlike `rchk.yml` and
`analyzers.yml`, which start out advisory. Each was also shown to fail: a
synthetic package with one bug of each kind passed an ordinary
`R CMD check --as-cran` with `Status: OK`, and failed all three jobs.

- **`rcnst`** sets `R_COMPILE_PKGS=1`, `R_JIT_STRATEGY=4` and
  `R_CHECK_CONSTANTS=5` for the whole check. R then compares the byte-code
  compiler's constants after every `.Call` whose arguments changed, and ends
  the process with `Fatal error: compiler constants were modified!` when one
  did. It does not see a corrupted integer, double or logical scalar, which
  the byte-code engine keeps unboxed, so `x <- 1L` never shares the constant.
  Strings and vectors are what it catches. A package without `src/` skips the
  check.
- **`rlibro`** installs the package, takes write permission away from that
  library and from the one holding its dependencies, proves a write now fails,
  and runs `R CMD check --install=check:00install.out` against it. That reuses
  the install rather than letting check make a fresh, writable one in
  `.Rcheck`, which would test nothing. The tarball is built with its
  vignettes, so their re-building runs against the read-only library too. A
  finding is a `Permission denied` or
  `Read-only file system` line that names one of those libraries. The path
  filter is what keeps a test that checks your own permission-error handling
  from counting. It runs on the runner, not in a container, because root
  ignores `chmod`.
- **`vnu`** renders the Rd with `tools::pkg2HTML(concordance = TRUE)` and
  validates it with the Nu HTML checker, via `W3CMarkupValidator` and
  `vnu.jar`, in a private library. Errors fail the job and name the Rd file
  and line; warnings are reported and do not. It needs R 4.4.0 or later, for
  `pkg2HTML`, and it installs none of the package's dependencies.

Optional inputs:

```yaml
    with:
      profile: full            # default; quick skips every job
      r-version: release       # default; CRAN runs rcnst and rlibro on devel
      timeout-minutes: 30      # default, per job
      env: |                   # extra env for the rcnst and rlibro check steps
        MYPKG_SLOW_TESTS=true
      allowed-warnings: |      # default empty; rcnst only, as in r-cmd-check.yml
        compiled code
```

`allowed-warnings` is [r-cmd-check.yml's](#allowed-warnings--one-warning-excused-the-rest-still-fatal),
for `rcnst`, the one job here that fails on a check WARNING: with a list,
`error_on` drops to `"error"` and a step re-reads `check/*.Rcheck/00check.log`
and fails on any warning not listed. `rlibro` fails on `R CMD check`'s exit
status, which a WARNING does not set, and `vnu` runs no check.

### `analyzers.yml` — static analysis, starting with `-fanalyzer`

The other two static checks here are narrow on purpose: `rchk.yml` reasons
about R's PROTECT discipline, `lto.yml` catches declarations drifting between
translation units. Neither looks at allocator lifecycle, which is the bug
class a vendored C parser actually carries — leak on an error path, free of a
partially built node, use after the stream is torn down.

GCC's `-fanalyzer` is a symbolic-execution pass covering exactly those:
`-Wanalyzer-double-free`, `-Wanalyzer-use-after-free`,
`-Wanalyzer-malloc-leak`, `-Wanalyzer-null-dereference`,
`-Wanalyzer-file-leak`. Unlike ASan and valgrind, which only see paths
something actually ran, it reaches code no test executes.

The flags go into `CFLAGS`, so this analyses C sources only. A `src/` with no
`.c` files is skipped with a notice. One with C fails if no compile in the
build carried the flags — a Makevars that replaces `CFLAGS` would otherwise
report "0 findings" without having analysed anything.

```yaml
jobs:
  analyzers:
    uses: pedrobtz/r-actions/.github/workflows/analyzers.yml@v1
```

It builds in an R-hub GCC container, writes a per-check table to the job
summary, uploads the build log, and — by default — does not fail the build.
That is the same trajectory `rchk.yml` takes, for the same reason: the known
cost of `-fanalyzer` is false positives on unusual control flow, and a package
meeting it for the first time should not be blocked while it works through
them. Turn the gate on once it is at zero.

```yaml
jobs:
  analyzers:
    uses: pedrobtz/r-actions/.github/workflows/analyzers.yml@v1
    with:
      fail-on-findings: true
      exclude: |
        src/cyaml*.c
      skip: |                      # compiled without the analyzer
        src/vendor
      container: ubuntu-gcc16      # default
      analyzer-flags: -fanalyzer   # default
      timeout-minutes: 45          # default
```

`exclude` is for vendored third-party sources: you are not going to fix
upstream's findings, and a report full of them is one people learn to skip.
Patterns match the same way `vendor.yml`'s do — an entry with no glob
character is a directory prefix, anything else is a glob — and are written
repo-relative (`src/cyaml*.c`) even though R compiles from inside `src/` and
the compiler says `cyaml.c`; the job puts the path back before matching.
Excluded findings are still shown in the summary, under their own heading,
rather than dropped.

`exclude` still pays for the analysis. When vendored code is too large to
analyse at all (MIR's generator ran GCC out of memory in zumir), list it in
`skip` instead: those files are compiled with `-fno-analyzer`, through a
per-object rule in the job's Makevars, so they produce no findings and cost
no analysis. Patterns are written as `exclude`'s are. List a wrapper that
`#include`s vendored code too: its object is the one compiled, while the
diagnostics name the vendored file. The summary lists the files skipped,
a `skip` that matches nothing warns, and one that covers every C file fails.

### `mutation.yml` — which changes does no test notice?

Coverage says a line ran, not that anything checked what it did. In
zuhttp's November 2026 reviews, 14 of the 16 bugs were in code the suite
already ran. Mutation testing measures that gap. [Mull](https://github.com/mull-project/mull)
changes the C one operator at a time (`<` to `<=`, a condition negated, a
call removed), reruns the tests, and the job lists each mutant no test
kills.

The caller builds its C tests with `$MULL_CC` and names the binaries:

```yaml
jobs:
  mutation:
    uses: pedrobtz/r-actions/.github/workflows/mutation.yml@v1
    with:
      build: make -C ctest zuh_ctest CC="$MULL_CC"   # one -c per file
      tests: ctest/zuh_ctest
```

Compile each source file in a command of its own (`-c`) and link separately,
as make does: Mull re-parses every file from its recorded command line. A
test kills a mutant by exiting non-zero. `include` and `exclude` are
regular expressions over source paths; the default excludes `vendor/` and
test directories. `mutators` picks Mull's mutators, and the default is Mull's
own set. The summary has a per-file table of killed and surviving mutants
and the first 200 survivors; the `mutation` artifact has them all.

It is slow, so call it on a schedule or by dispatch. On a pull request,
`pr-mutate: changed` (the default) mutates only the sources it changes, or
builds with Mull and runs the tests unmutated when it changes none, and
`pr-mutation-minutes` (8) stops mull-runner with a warning. A workflow that
calls this more than once gives each job its own `artifact-name`, or every
upload is called `mutation` and all but one are lost. Survivors are reported,
never gated. What does fail is a run that judged nothing: a test that fails
before anything is mutated, on any event, and, outside a pull request, fewer
mutants than `min-mutants` (1). Both used to end green. Set `min-mutants`
nearer the package's own number to notice a source list that shrank. Some survivors are equivalent mutants that change nothing observable,
and an allocation-failure branch survives unless the tests inject failures.
Read the list for statements nothing checks.

#### On a pull request: the lines it changed

`changed-lines-only: true` runs Mull on a pull request's changed lines only,
which makes it cheap enough to run on every push. The approach is Google's
diff-based mutation testing (Petrović and Ivanković, "State of Mutation
Testing at Google", ICSE-SEIP 2018). A score over a whole package is a
number to defend. A survivor on a line someone just wrote is a test they can
add while the change is still open.

- Mull's `gitDiffRef` keeps only the mutants on lines that differ from the
  pull request's merge base. Both the plugin and `mull-runner` apply it.
  A pull request that changes no C line that `include` and `exclude` keep
  stops before anything is installed.
- With `mutators` empty, the set is Mull's default plus `cxx_logical`,
  `cxx_calls` and `negate_mutator`. A negated condition, a removed call and
  a replaced return value are among the changes most likely to show a
  missing test, and on a few lines they cost little.
- Each changed line shows one mutant: its first survivor in `priority`
  order, or its first mutant if every one was killed. The default order puts
  comparison-boundary moves (`>` to `>=`) first, then negated conditions,
  reversed comparisons, removed calls and replaced return values,
  arithmetic, and increments last. Mull 0.35.0 has no mutator that swaps
  `&&` and `||`.
- `arid` skips code that no test checks on purpose. Each pattern is a Python
  regular expression, searched in the mutant's line and the lines either side
  of it. The default skips:
  - logging and printing (`Rprintf`, `REprintf`, `printf`, `fprintf`,
    `puts`, ...), the call and everything in it;
  - the arguments of R's error and warning calls (`error`, `Rf_error`,
    `warning`, `errorcall`, ...). Removing the call itself is still
    mutated;
  - defensive allocation checks: `if (!p)` or `if (p == NULL)` followed by
    an error, an `abort`, a `goto` or a `return NULL`.

  Vendored code and tests are already out, through `exclude`. Pass your own
  list to change the defaults, or an empty string to skip nothing.
- `pr-mutate` does not apply: the changed lines are narrower than the
  changed files. `pr-mutation-minutes` (8) counts from the start of the
  job, so a slow `apt` mirror or build leaves mull-runner less time rather
  than taking the job past `pr-timeout-minutes` (15). A binary the budget
  stopped or never started is named in the result's `error`; the survivors
  found before it still count.
- The job never fails on what it finds. A build or Mull failure is an
  `error` in the result, and the review says so. Its output, `mutants`, is
  one line of JSON for [`mutation-review.yml`](#mutation-reviewyml--survivors-as-review-comments).

On any other event, and with the input `false`, the workflow runs exactly as
before. [`examples/mutation-pr.yml`](examples/mutation-pr.yml) calls it next
to `r-mutation.yml` and the review. The weekly caller stays as it is.

### `r-mutation.yml` — mutation testing of a pull request's R code

The same diff-scoped mutation testing for the R code under `R/`, with
[mutator](https://github.com/PRL-PRG/mutator). It runs on pull requests only.

```yaml
jobs:
  r:
    uses: pedrobtz/r-actions/.github/workflows/r-mutation.yml@v1
```

mutator was chosen over [muttest](https://github.com/jakubsob/muttest). Both
were checked in their source, not their READMEs, in December 2026:

| | mutator 0.4.0 | muttest 0.3.0 |
| :-- | :-- | :-- |
| Changed lines only | `changes =`, `git_changes()` | no; subset by hand |
| Default operators | 19 of its 31 | none; the caller lists each |
| Tests per mutant | the test blocks that cover it | the whole suite |
| Stops at first failure | yes | no |
| Timeouts | calibrated from the clean run | from queueing (muttest#15) |
| Locations | top-level expression, refined | exact (treesitter) |
| Result | an R list | Stryker JSON |

On zumsgpack at 0020ee6, a local Mac with four workers, one mutant a line:

| Change set | Changed lines | Mutants run | Survived | Seconds |
| :--------- | ------------: | ----------: | -------: | ------: |
| PR 12's lines | 40 | 15 | 5 | 185 |
| PR 7's lines | 55 | 12 | 5 | 231 |
| zumsgpack#103's seven gaps | 7 | 4 | 4 | 221 |
| muttest over all of `R/` | | | | about 5,000 |

About 75 of those seconds are mutator's unmutated baseline run with
coverage, and about 85 are compiling the package. The seven lines of
zumsgpack#103 are seven known test gaps. Three of them are in
`R/classes.R`, which mutator cannot mutate (see the limitations below).
One mutant per line found three of the other four. On the fourth gap's line
it found a gap the issue had not listed: `limit <= 0` to `limit < 0`
survives, because nothing tests a limit of 0. Every mutant on those lines
(49 of them, 372 seconds) found all four.

How a run works:

1. The changed lines come from `git_changes()` against the pull request's
   merge base, under `R/` only. Tests, `exclude` and generated files
   (`R/RcppExports.R`, `R/cpp11.R`, `R/import-standalone-*.R`) are never
   mutated.
2. Every candidate mutant on those lines is located exactly, by comparing
   its parse tree with the original's.
3. Arid mutants are dropped:
   - anything inside `arid-calls`: `message()`, `packageStartupMessage()`,
     `rlang::inform()` and cli's output functions;
   - the message text of `message-calls` (`stop()`, `warning()`,
     `stopifnot()`, rlang's `abort()`, cli's `cli_abort()`, ...). That covers
     its strings, its `call.` argument, and anything `paste()`,
     `sprintf()`, `format()` or `c()` builds there. Removing the call is
     still mutated.
4. One mutant per line is chosen by `priority`, before any test runs. The
   default order puts first a moved comparison boundary, a negated
   condition, `&&` and `||` swapped, a dropped argument and a replaced
   return value. Last come a deleted statement and a replaced constant.
   `line_delete`, which removes a whole line, is never chosen. `max-mutants`
   (50) caps the run, best operators first.
5. mutator runs only those mutants, each against the test blocks that cover
   its line.

`env` takes `NAME=VALUE` lines, set before mutator compiles the package, as
in `coverage.yml`. `pr-mutation-minutes` (8) bounds the mutation step,
compile and baseline included: past it mutator is stopped, and the result's
`error` says the budget was spent. The job's own cap is `pr-timeout-minutes`
(15). The zumsgpack pilot's whole job took about three minutes.

mutator has no hook for choosing mutants, so the workflow wraps three of
its internal functions. That is why it installs mutator from GitHub at a
pinned commit, `mutator-ref`, and checks for those functions before using
them. A commit without them fails the run with a message that says so. The
result is the same `mutants` JSON as mutation.yml's.

Limitations:

- mutator drops every mutant of a file whose mutants it cannot parse back.
  In a UTF-8 locale, `deparse()` writes a bidi control character such as
  `"\u202a"` as itself, and R's parser refuses it. zumsgpack's
  `R/classes.R` gets no mutants for that reason. The summary names each
  such file.
- A deleted statement is shown at the first line of the statement it
  removes.

### `mutation-review.yml` — survivors as review comments

Posts the survivors of `mutation.yml` (with `changed-lines-only`) and
`r-mutation.yml` as one pull-request review, each comment on its line:

> `x > hi` → `x >= hi` survived: no test failed. A test at the boundary
> would catch it.

It writes to the pull request, so pin it by commit SHA, as `cran-release.yml`
and `cran-accepted.yml` are, rather than at `@v1`, which moves:

```yaml
  review:
    needs: [c, r]
    if: ${{ !cancelled() && (needs.c.outputs.mutants != '' || needs.r.outputs.mutants != '') }}
    permissions:
      pull-requests: write
    uses: pedrobtz/r-actions/.github/workflows/mutation-review.yml@4362d005d12fd6b07289ad5bb1455a884508442b # v1.61.0
    with:
      results: ${{ toJSON(needs.*.outputs.mutants) }}
```

It is a separate workflow because it writes. A reusable workflow cannot hold
more than its caller grants, so `pull-requests: write` in the mutation
workflows would fail every caller that did not grant it. It also keeps the
write token away from the jobs that run the package's code. The review job
checks nothing out and runs nothing of the package. `report.yml` is the same
arrangement for `fuzz.yml`.

- **One review per run.** A later run leaves alone a comment whose mutant
  still survives. It deletes the comments whose mutant is now killed or no
  longer exists, and posts only what is new. A comment is only deleted as
  gone when its tool finished: a run that failed to install, build or stay
  inside its budget, or did not run, leaves its earlier comments in place.
- **Feedback.** The job summary lists each survivor from an earlier run as
  killed, still surviving, or not mutated this time. That is the signal
  that a comment led to a test.
- **`max-comments`** (10) caps the comments on the pull request at once.
  The rest are listed in the job summary, and the review links to it. A
  survivor on a line the diff does not show is listed, not posted.
- **Forks.** A pull request from a fork gets a read-only token, whatever the
  caller asks for. There the survivors go to the job summary only.
- **Never red.** Neither the review nor the mutation jobs fail on a
  survivor, and an API error is a warning and a summary line.

### `assurance.yml` — does the package do what its assurance file says?

The portfolio standard, `pedrobtz/packages:claude/shared/assurance.md`,
says what a package must check by the kinds of package it is: `compiled`,
`untrusted-input`, `spec`, `lifecycle`, `emits`. Each package records how
it meets that in `.agents/assurance.md`, from that repository's
`templates/assurance.md`. This job holds the file to it, and fails on:

- a kind the standard does not know;
- a required check with no row;
- a `done` that no workflow under `.github/workflows/` backs: the row's
  workflow must call the r-actions workflow of that name, or say `(own)`;
- `sanitizers` marked `done` by a caller without `asan: true`, or with
  `profile: quick`: ASan never runs there, and the standard asks for both;
- a required table that is missing or empty;
- a Boundaries row without an oracle, or with "no crash" as its oracle;
- an empty cell, or a `gap` or `n/a` with no issue or reason.

A package that is none of the kinds, such as one of plain R, writes `none`
under `## Kinds`. It needs no checks and no tables, and its Limits rows are
still read.

A tracked gap, `gap #<issue>`, passes. The file exists to say what is not
covered yet.

```yaml
jobs:
  assurance:
    uses: pedrobtz/r-actions/.github/workflows/assurance.yml@v1
```

It takes seconds, and it is not gated: the file it checks is Markdown under
a dot directory, which the gate counts as documentation.

A second step holds the package's own workflows to `ci.md`'s gating rule.
A job that a pull request starts must do one of these:

- call an r-actions workflow, which gates itself;
- `needs: changes` and start its `if:` with
  `${{ !cancelled() && needs.changes.outputs.docs-only != 'true'`;
- admit only other events in its `if:`, as a schedule-only soak does;
- say why it runs anyway, with `# ungated: <reason>` on the line above its
  key.

`pkgdown` and `coverage` workflows are exempt, since a caller that still
starts them on pull requests runs them on a documentation change too, and so
is a workflow whose `pull_request` trigger lists `paths`. A `paths-ignore` list is a finding. With `ungated-jobs: warn`, the
default for now, each finding is an annotation and a line in the job
summary; `ungated-jobs: fail` fails the job. The default becomes `fail` once
the portfolio is clean.

```yaml
jobs:
  assurance:
    uses: pedrobtz/r-actions/.github/workflows/assurance.yml@v1
    with:
      ungated-jobs: fail
```

## Usage

### `cran-release.yml` — tag what was submitted to CRAN

Tags the submitted commit and opens the development-version bump, from the
`CRAN-SUBMISSION` file `devtools::submit_cran()` writes. Commit that file after
submitting, and the push is the whole release step:

1. The commit named by the file's `SHA` is tagged with the bare version
   (`0.1.0`, not `v0.1.0`), after checking that its `DESCRIPTION` carries the
   file's `Version`.
2. The `<pkg> <version>` release is created, with that version's `NEWS.md`
   section, taken from the submitted commit, as its notes.
3. A `[skip ci]` pull request bumps the default branch to `<version>.9000`
   and adds `# <pkg> (development version)` to `NEWS.md`. Merge it once CRAN
   accepts. It is skipped when the default branch has already moved off the
   submitted version.

**Only a push to the default branch releases.** A pull request that adds
`CRAN-SUBMISSION` changes the watched file on its own branch first; that push
does nothing, and the merge releases. A manual run works from any branch. The
bump branch is rebuilt by force only while every commit on it is this
workflow's own; with anyone else's, it is left alone and the run warns.

**A resubmission of the same version moves the tag.** `submit_cran()` writes
a new `SHA`, and committing it re-tags, refreshes the release and rebuilds the
bump branch. No check against CRAN is needed: CRAN refuses a version it
already publishes, so only the newest submission of a version can be the one
it accepted.

```yaml
on:
  push:
    branches: [main]  # the default branch; a push to another releases nothing
    paths: [CRAN-SUBMISSION]
  workflow_dispatch:

permissions:
  contents: write
  pull-requests: write

jobs:
  cran-release:
    uses: pedrobtz/r-actions/.github/workflows/cran-release.yml@v1
```

Two settings on the caller's side:

* `CRAN-SUBMISSION` belongs in `.Rbuildignore`, **not** `.gitignore` (where
  `usethis` templates often put it). Ignored, the submitted SHA exists on one
  laptop only, and a release done from anywhere else has nothing to tag.
* The bump needs *Settings → Actions → General → Allow GitHub Actions to
  create and approve pull requests*. Without it the tag and release are made
  and the last step fails; pass `bump: false` to skip it instead.

**A tag GitHub refuses is left to you.** GitHub does not let the workflow
token create a ref on a commit whose `.github/workflows/` files differ from
the default branch, and no `permissions:` key grants that. It happens when a
workflow changes between the submission and the commit of `CRAN-SUBMISSION`
(imf.data 0.3.0). The bump pull request still opens; the release does not,
and the job fails with the commands to push the tag with your own
credentials and rerun the workflow, which then makes the release.

| input | default | |
|---|---|---|
| `file` | `CRAN-SUBMISSION` | path of the submission record |
| `bump` | `true` | open the `<version>.9000` pull request |

### `ci-minutes.yml` — where an account's runner minutes go

The free plan runs 20 jobs at once across all repositories of an account, 5 of
them on macOS, so one repository's jobs delay every other's. This workflow
counts the last week and writes one issue, updated in place each time:

```yaml
on:
  schedule:
    - cron: "41 6 * * 1"
  workflow_dispatch:

jobs:
  ci-minutes:
    permissions:
      issues: write
    uses: pedrobtz/r-actions/.github/workflows/ci-minutes.yml@v1
```

One caller serves the whole account; put it in the repository that should hold
the issue. For each repository the table has the minutes by event (pull
request, push, schedule, dispatch), those of the pull requests that went to the
repository's own jobs rather than a shared workflow's, the macOS minutes, and
the longest wait for a runner. Below it are the 20 jobs that used most.

| Input | Default | |
|---|---|---|
| `repositories` | every public one of the owner, not archived, not a fork | `owner/name`, one per line |
| `days` | 7 | how far back to count |
| `issue-title` | `CI runner minutes` | the issue to write; empty for the job summary only |
| `timeout-minutes` | 20 | |

A wait is measured from a run's start to its first job's, since later jobs may
be waiting for an earlier one. macOS and Windows are recognised by the job's
name. The event is known and the `quick` or `full` profile is not, so a pull
request labelled `full-ci` counts with the rest. Counted on 31 December 2026,
81 repositories with 4,656 runs took 88 seconds and 37 of the 1,000 GraphQL
points the job's token has an hour.

### `cran-checks.yml` — read CRAN's check results every day

CRAN re-checks every published package on its own farm, on flavours and
additional checks (valgrind, the sanitizers, M1mac, noLD, musl) that no CI
here reproduces. A problem there comes with a fix-before date, and CRAN emails
only once that date is set. This workflow reads the results daily and keeps
one issue per package:

- **opened** when a flavour reports `min-severity` or worse (`NOTE` by
  default), an additional check lists the package, CRAN sets a deadline, or
  the package is archived, and **assigned** to the repository's owner;
- **updated** when the findings change: the body is replaced with the current
  table and CRAN's output, and a comment that @mentions the owner says what
  changed, since an edit notifies nobody;
- **closed** when every check is OK again, and **reopened**, not duplicated,
  when a problem comes back or the issue was closed while CRAN still showed
  it.

A run that finds what the issue already reports touches nothing, so a
problem that lasts a month is one issue and one notification, not thirty.
Closing the issue as *not planned* silences those findings until they change,
for a NOTE you have decided to live with until the next release.

The assignment and the mention are what reach a phone: GitHub Mobile pushes
those, not a new issue in a repository you watch.

```yaml
on:
  schedule:
    - cron: "23 7 * * *"
  workflow_dispatch:

name: cran-checks

jobs:
  cran-checks:
    uses: pedrobtz/r-actions/.github/workflows/cran-checks.yml@v1
    permissions:
      issues: write
```

It reads CRAN's own data with base R (`tools::CRAN_package_db()`,
`CRAN_check_results()`, `CRAN_check_details()`, `CRAN_check_issues()`): four
downloads, no package to install, about a minute a run. It **never fails the
check**: a package not yet on CRAN passes quietly, and a CRAN outage is a
warning that leaves the issue as it was.

| Input | Default | |
| --- | --- | --- |
| `package` | `Package:` in DESCRIPTION | the package to look up |
| `min-severity` | `NOTE` | `NOTE`, `WARNING`, `ERROR` or `FAILURE`; additional checks, deadlines and archival always count |
| `label` | `cran-alert` | the issue's label, created if missing |
| `on-problem` | `issue` | `summary` only writes the job summary |
| `assignees` | the repository's owner | comma-separated logins to assign and mention; `none` for nobody |

Until December 2026 one job in a private repository watched every package; it
stopped for a month when that repository ran out of Actions minutes. Each
package watching itself runs on public minutes, and its issue is where the
package's other work is tracked.

### `cran-accepted.yml` — close out a release once CRAN publishes it

`cran-release.yml` opens the `post-release-<version>` pull request when the
submission is committed, and it waits there for CRAN. This notices the
acceptance on a schedule, from CRAN's own `DESCRIPTION` for the package
(`Version:` equal to the one in `CRAN-SUBMISSION`), and then:

1. merges the `post-release-<version>` pull request, with a `[skip ci]`
   subject. Where a ruleset or a conflict refuses the merge, it comments on
   the pull request once, @mentioning the owner, and leaves it;
2. closes the open issue titled `v<version>`, unless it still has open
   sub-issues: then it warns and leaves it, since where that work goes is
   the maintainer's call;
3. keeps an issue for the next version in a milestone of the same title,
   due `reminder-days` (42) after the publication, the earliest next
   submission. It uses the lowest open `v<x>` issue labelled `stage` above
   the published version, so a planned `v0.2.0` is kept, or opens
   `v<patch bump>`. A milestone with another date is moved; an issue
   already in another milestone is left there, with a warning;
4. keeps one `cran-release` issue, "CRAN release reminder: open from
   <date>", on the same date, closing any older one.

Each step looks before it writes, so the daily runs after the close-out do
nothing. Run it as a second job beside `cran-checks.yml`, with the permissions
it writes with; pin it by commit SHA, as `cran-release.yml` is:

```yaml
  cran-accepted:
    uses: pedrobtz/r-actions/.github/workflows/cran-accepted.yml@<sha> # v1.52.0
    permissions:
      contents: write
      pull-requests: write
      issues: write
```

| Input | Default | |
| --- | --- | --- |
| `file` | `CRAN-SUBMISSION` | the submission record |
| `merge` | `true` | merge the post-release pull request |
| `close-version-issue` | `true` | close the `v<version>` issue (not while it has open sub-issues) |
| `next-version` | `true` | keep the next version's issue in a milestone due on the earliest next submission |
| `reminder` | `true` | keep the dated `cran-release` reminder |
| `reminder-days` | `42` | days from publication to the next submission: the reminder's date and the milestone's due date |
| `assignees` | the repository's owner | who is @mentioned when the merge is refused; `none` for nobody |

### `ci-label.yml` — main's CI as a label on the version issues

A project board card is an issue, and GitHub Projects has no field for a
repository's CI. This keeps one of two labels on the package's open version
issues (labelled `stage`, titled `v<version>`): `main:failing` when the
latest conclusive run on the default branch of any workflow in `workflows`
failed (the label's description names them), `main:passing` when none did.
Cancelled and skipped runs are passed over, pull request runs never count,
and nothing changes while no listed workflow has a conclusive run. Every
write looks first. It needs only the repository's own token, so a board can
show every package's CI without a personal token or a private repository
polling them. Call it on `workflow_run` of the same workflows
([`examples/ci-label.yml`](examples/ci-label.yml)).

| Input | Default | |
| --- | --- | --- |
| `workflows` | `R-CMD-check` | workflow file names whose latest run on the branch sets the label |
| `branch` | the default branch | the branch to read |
| `passing-label` | `main:passing` | |
| `failing-label` | `main:failing` | |

### `pkgdown.yml` — the site, without the agent instructions

Builds the pkgdown site and deploys it to `gh-pages`, as r-lib's
`pkgdown.yaml` example does, with one difference: `CLAUDE.md` and `AGENTS.md`
never become pages.

pkgdown renders every top-level `.md` file as a page, and nothing in
`_pkgdown.yml` or `.Rbuildignore` opts one out: `pkgdown::package_mds()`
skips a hardcoded list (README, LICENSE, NEWS, `cran-comments.md`, the issue
and pull request templates) and nothing else. A package that keeps its agent
instructions at the root, where an `@` import in `CLAUDE.md` has to resolve,
therefore publishes them as `CLAUDE.html`, linked from the sitemap and found
by the site search. The workflow deletes the files from its throwaway checkout
before the build. It then deletes from the pages branch any page an earlier
deploy published for them, because the deploy itself runs with `clean: false`.
That means both the `.html` page and the `.md` copy pkgdown 2.1 and later
writes beside it for `llms.txt`, which is the agent file's text verbatim.

It deploys with `force: false` and `clean: false`, so the coverage badge
`coverage.yml` commits to `gh-pages` between deploys survives. It deploys only
from the default branch and from a published release, never from a pull
request or another branch the caller also builds.

The example runs on main and on releases only, never on a pull request, so a
broken build shows on main after the merge. Before merging a change to the
site, build it locally: `Rscript -e 'pkgdown::build_site(preview = FALSE)'`.

Copy [`examples/pkgdown.yml`](examples/pkgdown.yml) into your package as
`.github/workflows/pkgdown.yaml`:

```yaml
on:
  push:
    branches: [main]
  release:
    types: [published]
  workflow_dispatch:

name: pkgdown.yaml

jobs:
  pkgdown:
    concurrency:
      group: pkgdown
    permissions:
      contents: write
    uses: pedrobtz/r-actions/.github/workflows/pkgdown.yml@v1
```

A caller that keeps a `pull_request` trigger still works: it builds the site
there without deploying it, on a documentation-only change too. Keep its job
named `pkgdown`: `assurance.yml` exempts that name from the documentation-only
gate.

| input | default | |
|---|---|---|
| `exclude` | `CLAUDE.md`, `AGENTS.md` | top-level Markdown files kept off the site, one per line |
| `extra-packages` | | more packages to install, in setup-r-dependencies' syntax |
| `env` | | `NAME=value` lines set for the build |
| `pre-build` | | shell command run before the build, such as starting a service |
| `deploy` | `true` | deploy from the default branch and from releases |
| `branch` | `gh-pages` | branch the site is deployed to |
| `timeout-minutes` | `30` | timeout for the job |
| `manylinux` | `false` | install CRAN binaries from Posit Package Manager's manylinux repository, which need no system packages |

From the repository for the runner's Ubuntu release, pak installs every
system requirement a dependency declares, build-time headers included, even
though the package arrives as a binary. For one package's site that was 17
apt packages: `libuv1-dev` and `cmake` for fs, a second pandoc, image
libraries. On a slow Ubuntu mirror that step timed the job out.
`manylinux: true` takes binaries from the manylinux repository instead. They
bundle the libraries they link, so pak skips their system requirements. A
package that has to build from source still gets its own.

### Quick by default, full on demand

Run everything on every push to a pull request and one job decides how long
you wait: gctorture at step 20. On one package it took 36 minutes of a
36-minute run, where the next slowest job took under seven. The full set then
ran again on the push to main after merge, largely against the tree the pull
request had already checked — a pull request run checks the merge with its
base, not the branch alone. Across three packages that second run was 28 to
39% of the runner time their pushes and pull requests used.

`profile` splits the two. Five workflows take `profile: quick` and do less:

| Workflow | `quick` | `full` (the default) |
|---|---|---|
| `r-cmd-check.yml` | `quick-runners` (Ubuntu, R-release) and `quick-containers` (`clang23`); no `nosuggests` or `nold` | `runners`, `containers`, and `nosuggests` and `nold` when on |
| `gctorture.yml` | `quick-step` (500) | `step` (100) |
| `sanitizers.yml` | UBSan only | UBSan, and the `asan` job when on |
| `valgrind.yml` | skipped | runs |
| `cran-special.yml` | skipped | `rcnst`, `rlibro` and `vnu` |

The profile chooses which checks and legs run; how long each may take on a
pull request is the [pull-request budget](#pull-request-budgets), whatever
the profile. A `full` pull request therefore runs `gctorture.yml` at
`quick-step` too.

The caller picks the profile, and a caller that passes nothing gets the
workflow it had before this input existed. `auto` hands the choice to the
shared gate, [below](#documentation-only-changes), which reads the event and
the pull request's labels. The examples pass:

```yaml
    with:
      profile: auto
```

Quick on each push to a pull request. The examples do not run on a push to
main at all ([below](#pushes-to-main)). The full set runs on a manual dispatch
(`gh workflow run <caller> --ref main`) and on a schedule, and the examples
schedule it weekly. A merge therefore costs nothing, and the full set runs
where someone asks for it: before a release, or once at the end of a series of
merges. A pull
request that touches something the quick set cannot see — a Windows-only code
path, a Suggests guard — takes the `full-ci` label and runs every check while
the label stays on, each within its
[pull-request budget](#pull-request-budgets). The examples list `labeled` and
`unlabeled` among the
`pull_request` types so that adding or removing a label starts a new run. Any
label starts one, and the concurrency group below cancels the one it replaces.
Callers that keep a `push:` trigger and want the old behaviour, full on every push to main, can write
`github.event_name == 'pull_request' && !contains(...labels..., 'full-ci') && 'quick' || 'full'`,
which still works.

The cost, stated rather than hidden: a failure only the full set catches is
found at the next full run, the weekly one or a dispatched one, not on the
pull request or the merge that brought it. The usual
answer to that is a merge queue, which runs the full set on the would-be merge
commit and merges only if it passes, but merge queues need a repository owned
by an organization; on a personal account `merge_group` never fires. Where one
is available, add `merge_group:` to the triggers and `auto` makes that run
full.

Anything other than `quick` runs full, so a typo costs minutes rather than
coverage.

#### Pull-request budgets

**A pull request gets a pull-request budget whatever its labels.** `full-ci`
widens *what* runs — `profile: auto` resolves to `full`, so the full
matrix, the ASan containers, valgrind and cran-special all run — but every
job stays inside a budget sized for a pull request, aiming at ten minutes. The
full-strength budgets run on `schedule` and `workflow_dispatch` only, which is
also how a release commit gets its full run
(`gh workflow run <caller> --ref <branch>`). Nothing changes on those two
events.

Before v1.59.0 the label handed a pull request the schedule's budgets, and
maintainers waited hours on it: zukomp's libFuzzer job took 3 h 32 min on a
`full-ci` pull request, zucbor's valgrind 43 minutes and its allocation
sweep 17.5, zuhttp's gctorture at step 100 18
([#179](https://github.com/pedrobtz/r-actions/issues/179)).

| Workflow | On a pull request, `full-ci` included | Input (default; 0 turns it off) |
|---|---|---|
| every workflow with a job timeout | the job timeout is the smaller of `timeout-minutes` and this, so a slow or stuck job fails rather than holding the pull request | `pr-timeout-minutes` (15) |
| `gctorture.yml` | `quick-step`, never `step`, under a test budget that fails red | `pr-test-timeout-minutes` (10) |
| `fuzz.yml` | at most this many seconds of fuzzing | `pr-max-total-time` (120) |
| `valgrind.yml` | R CMD check `--use-valgrind --no-tests`, then the testthat files one by one under valgrind until the budget is spent | `pr-test-minutes` (5) |
| `cran-special.yml` | rcnst the same way; rlibro and vnu unchanged | `pr-test-minutes` (5) |
| `alloc-failure.yml` | every k-th allocation, k chosen to fit, spread over the whole range; `min-target-hits` scaled to the share swept | `pr-sweep-minutes` (6) |
| `mutation.yml` | the changed sources only, or build-only when none changed; mull-runner stopped at the budget with a warning. With `changed-lines-only`, the changed lines only, and the budget counts from the start of the job | `pr-mutate` (`changed`), `pr-mutation-minutes` (8) |
| `r-mutation.yml` | the changed R lines only, one mutant each, at most `max-mutants`; mutator stopped at the budget, reported in its result | `max-mutants` (50), `pr-mutation-minutes` (8) |
| `sanitizers.yml` | each UBSan leg builds the package once, inside R CMD check, and verifies that build | — |
| `r-cmd-check.yml`, `sanitizers.yml` | the R-hub container legs (`containers`, `asan`) restore their dependencies from the cache, newest entry for the image, R version and DESCRIPTION; a schedule and a dispatch install afresh and save; an install stopped by the time limit saves what it had built, and the next push goes on from there | `container-cache` (true) |

Each budget shortens rather than drops: a pull request still runs every kind
of check it ran before. What it gives up, and where that goes:

- **valgrind and rcnst** run the files a pull request touches first — the
  changed `tests/testthat/test-*.R` and the `test-<name>.R` of each changed
  `R/` or `src/` file — and then the rest in an order that rotates with the
  run number, so successive pushes reach different files. The step summary
  lists the files that ran and the ones not reached. A package whose `tests/`
  holds scripts other than `testthat.R`, or whose `testthat.R` does more than
  load packages and call `test_check()`, runs its whole suite as before.
- **alloc-failure** samples positions across the range rather than sweeping
  its first few, so a pull request still reaches the late allocations.
- **mutation** on a pull request mutates what it changed, which is the
  question a pull request asks; the schedule mutates everything.
- **gctorture**: a finding only step 100 makes lands at the next scheduled
  run, or the dispatch before a release.

A caller that already chose per event — zukomp, zuhttp and the others that
pass `github.event_name == 'pull_request' && 15 || 90` and the like — keeps
working: its pull-request values are already inside the caps, so the caps
change nothing for it, and those expressions can now be dropped. To keep a
longer pull-request run for one job, set its input to 0.

#### Container installs: P3M first, retried

The R-hub container legs (`r-cmd-check.yml`'s `containers`, `nosuggests` and
`nold`, `sanitizers.yml`'s `asan`, `analyzers.yml`) install their
dependencies from P3M's source repository
(`https://packagemanager.posit.co/cran/latest`) in place of the image's CRAN
mirror, after r-hub's own R-devel binaries where there are any (P3M has none for
R-devel on Linux), and retry an install that failed on a download, up to three times,
the last from the image's own CRAN. A compile error is not retried.
`threadcheck.yml` and the default of `arch.yml`'s dependency command do the
same. `threadcheck.yml` fails when a download still fails on the last attempt,
and does not go on to the tests without the package.

This is a rule for every job here: packages come from P3M, and
cloud.r-project.org is only what a failed download falls back to. Jobs on a
runner get it from `r-lib/actions/setup-r`, which uses P3M by default.
`tests/lint-workflows.py` fails on a job that does otherwise.

On 30 December 2026 clang23 failed in five packages within seconds of asking
cloud.r-project.org for a version released that day, while the runner legs,
on P3M, did not ([#106](https://github.com/pedrobtz/r-actions/issues/106)).

#### A slow Ubuntu mirror

GitHub's runners take Ubuntu packages from a mirror next to them,
`azure.archive.ubuntu.com`, and that mirror is at times very slow for one
machine while the others are fine. Of 887 runner jobs in 8 packages between 24
and 31 December 2026, 16 (1.8 %) took over 5 minutes to install R and its
dependencies, which usually takes 0.5 to 1, and 12 of those were cancelled at
their time limit. apt ran at 0.1 to 0.4 MB/s there, against 10 or more, while
the Actions cache reached 6 to 58 MB/s on the same machines. The image lists
`archive.ubuntu.com` as a second mirror, but apt moves on from a mirror that
stalls, not from one that is slow.

So every job that installs with apt on a runner first times a 1.8 MB file from
the mirror (`Avoid a slow Ubuntu mirror`). Under 1 MB/s it times the second
one too, and puts the slow mirror last if the second is more than twice as
fast. Both speeds are in the log, and a switch leaves a notice on the run. It
takes a second or less on a good machine and 10 at most, and never fails the
job. A mirror that turns slow later in the job is not caught: 2 of the 16 were
fast at first. macOS, Windows, containers and images without
`/etc/apt/apt-mirrors.txt` are left alone.

#### Cancel what a new push supersedes

The examples also cancel a pull request's run when a new push replaces it:

```yaml
concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: true
```

`github.run_id` gives every push to main a group of its own, so nothing on
main is cancelled or left pending behind another run. With `github.ref` in
its place, a second merge landing while the first was still being checked
would cancel that check, and the first merge would never finish one.

This belongs in the caller and never in the reusable workflows. Inside a
called workflow `github.workflow` and `github.ref` are the *caller's*, so a
group written there names the caller's own group — which GitHub cancels as a
deadlock — and the group of every sibling call in the same file.
`tests/lint-workflows.py` fails on a reusable workflow that declares one.

#### Pushes to main

The examples carry no `push:` trigger, apart from `cran-release.yml`, which
watches `CRAN-SUBMISSION`, and the caller's own pkgdown workflow, which
deploys the site. A pull request's run already checks the merge of its head
with main, so the push after merge checks the same tree a second time. On a
free account that second run is paid for by every other package: on
2026-11-11, 111 of the 206 runs queued across forty packages were pushes to
main, and one housekeeping sweep merged into 28 packages queued 272 jobs.
Callers that keep `push:` still work as before.

What this gives up is two merges checked against a main that the other one
has since changed: a conflict in meaning, not in text. The schedule finds it.
A personal account has no merge queue to find it at merge time.

Coverage follows: the example measures main weekly and on demand, and the
`badge` job writes the badge on a scheduled or dispatched run of the default
branch as it does on a push.

#### Scheduled runs skip a commit they have checked

A scheduled run of a gated workflow looks up that workflow's last successful
scheduled run. If it was on the same commit, every gated job is skipped, and
the gate reports `scope: unchanged`. Most packages are idle in a given week,
and their full sets used to queue behind the active ones'.

What sits under a commit still moves: the containers, R-devel, CRAN's
packages. So a scheduled run in the first seven days of a month runs whatever
the commit. A manual dispatch always runs. The lookup needs `actions: read`,
which a caller's token need not hold, so the gate falls back to an anonymous
request, which a public repository answers. If neither answers, everything
runs.

A failed run is not a successful one, so a package whose scheduled run went
red runs again at the next slot even on the same commit.

`fuzz.yml` is exempt. A campaign on the same commit still explores new
inputs, and the corpus cache carries it from one scheduled run to the next.

**Give each package its own slot.** The examples' crons are examples. Forty
packages that copy `47 4 * * 1` start forty full sets on the same minute.
Spread them: a different hour and weekday per package, a different minute per
workflow.

### The settle timer and the tier gate

Each push to a pull request used to run the whole quick set, which takes the
wide gctorture step, the sanitizers, rchk and lto with it, and a pull request
is pushed many times before it is ready. The concurrency group cancels a
superseded run, but only after it has taken its runners. The settle timer
makes a further push wait first, holding no runner, so that a push the next
one replaces within the wait costs almost nothing. The tier gate gives each
workflow one check that a ruleset can require, so that nothing merges until
the push that is merged has run everything. Both are enforced by GitHub: an
environment's wait timer and a ruleset. Neither depends on whoever pushes
remembering a rule.

**When a run waits.** The shared `changes` job sets `settle` on a
`pull_request` event whose action is `synchronize` (a further push), when the
pull request changes code, unless the caller workflow's last completed run on
the pull request failed. Every job beside `changes` then names the caller's
`settle-environment` (default `ci-settle`) with `deployment: false`: it waits
there for the environment's wait timer, as *Waiting* in the run, and only
then asks for a runner. No deployment is recorded. A new push cancels the
waiting run, and its own wait starts again from zero.

Nothing waits on a pull request's first run (`opened`), a `reopened`, a
label change, a schedule, a manual dispatch, a push to main, a documentation
or metadata change, or in a private repository (which runs one quick check
anyway). Nothing waits after a red run either ("sticky red"): the run that
follows a failure runs everything at once, because whoever is fixing it wants
the answer now. Cancelled runs do not count; one cancelled while it waited
says nothing. If the runs API cannot be read, the run settles. With no
environment of that name, or one without a wait timer, nothing waits: the
setup below is what turns it on.

**The follow-up legs run at once.** r-cmd-check does not make every push
wait for its answer. Its `quick-runners` and `quick-containers` legs (Ubuntu
R-release and `clang23` by default) never wait, so under the quick profile
its R CMD check is exactly what it was. Under `full-ci`, Windows R-release
runs at once too, and macOS R-release when the push (`before...after`)
changes `src/` or its changes cannot be listed; the other legs, `nosuggests`
and `nold` wait. The `changes` job lists these legs in its `followup-runners`
output, as `os/r` for a runner leg and the image name for a container; a leg
matches only by that exact text, so `macos-14` is not `macos-latest`.

| A further push to a pull request | At once | After the wait |
|---|---|---|
| no label | r-cmd-check's quick legs | every other gated job: sanitizers, gctorture, rchk, lto, analyzers, and the rest the caller runs |
| `full-ci` | the quick legs, Windows R-release, and macOS R-release when `src/` changed | the rest of the full set |
| `ci:docs`, `ci:minimal`, `skip-ci:<workflow>` | what the label leaves, as before | nothing: these never wait |
| after a red run | everything | nothing |

**The tier gate.** Every gated workflow ends with a job named `tier gate`
that needs every other job and runs `if: always()`. It passes when every job
passed or was skipped, and fails on anything else, a cancelled run included.
It is never skipped itself, because a skipped required check counts as
passed. From a caller its check is `<calling job> / tier gate`:
`R-CMD-check / tier gate`, `sanitizers / tier gate` and so on. A label that
skips jobs leaves the gate green on what ran. `tests/lint-workflows.py` fails
a heavy job that does not name the settle environment, and a job missing from
the gate's `needs`.

**Setup, once per repository.** Callers need no edit.
`scripts/setup-tier-gate.sh` creates the environment and the ruleset. It is a
dry run until `--apply`, and running it again updates both:

```sh
scripts/setup-tier-gate.sh pedrobtz/zusmt            # what it would do
scripts/setup-tier-gate.sh pedrobtz/zusmt --apply    # environment and ruleset
scripts/setup-tier-gate.sh pedrobtz/zusmt --only environment --apply
```

It puts the environment `ci-settle` with a 20-minute wait timer (`--wait`)
and no branch policy, and a ruleset named `tier-gate`, separate from any
other: on the default branch, enforced, with no bypass actors, requiring each
`<calling job> / tier gate` from the GitHub Actions app. The checks come from
the repository's own callers (`--ref` reads another branch's). A check is
required only where it is sure to report on every pull request: a caller
triggered by `pull_request` with no `paths` filter, a calling job with no
`if:` of its own (a skipped calling job reports no tier gate, and a required
check that never reports blocks every merge), and an r-actions ref that has
the gate. Everything left out is listed with the reason. With no bypass
actors, `gh pr merge --admin` is refused too while a gate is pending or red.

**What it costs.** A further push waits the timer before its heavy jobs
start, 20 minutes by default, and the waiting jobs use no runner minutes.
Each gated workflow adds one `tier gate` job of a few seconds per run. A
wait timer in a private repository needs GitHub Enterprise; on another plan
the environment cannot carry one, so nothing waits there.

**Failure modes.** A required check that never reports blocks every merge:
a caller renamed, a calling job given an `if:`, a caller moved behind a
`paths` filter, or `@v1` pinned back before the gate existed. Rerun the setup
script after any such change. A run cancelled by a new push leaves its gate
red on the old commit, which does not matter: the ruleset reads the gate of
the pull request's head.

**The escape hatch** is the ruleset. Turn it off, or delete it, from the
repository's Settings → Rules, or:

```sh
gh api -X DELETE repos/OWNER/REPO/rulesets/$(gh api repos/OWNER/REPO/rulesets --jq '.[] | select(.name == "tier-gate") | .id')
```

To stop the waiting, delete the environment, or pass
`settle-environment: ""` from a caller.

### Documentation-only changes

A push or pull request that changes documentation only skips every job in
r-cmd-check, sanitizers, valgrind, lto, gctorture, rchk, analyzers,
cran-special, arch, fuzz and alloc-failure. Each shows as *skipped*, which
GitHub counts as passing for a required check. The ungated workflows run
whenever their caller starts them, vendor among them. coverage and pkgdown are
ungated too, but the examples start neither on a pull request; a push to main
deploys the site, documentation-only or not.

A change to `DESCRIPTION`, `README.Rmd` or `README.qmd`, alongside nothing but
documentation, is package metadata rather than code: a version bump, a new
URL, a reworded Description. It runs r-cmd-check's `quick-runners` legs — one
Ubuntu R-release check by default, whatever `profile` says — and skips the
containers, `nosuggests`, `nold` and every other gated workflow. Any other
file in the same change runs everything as usual.

Documentation means, and only means:

| Counts | Why |
|---|---|
| `*.md` at the top level — README, NEWS, cran-comments | nothing checked here reads it; the checks run with `_R_CHECK_CRAN_INCOMING_=false`, so not even the URL checks do |
| `*.md` under a dot directory — `.github/`, `.agents/` | a package does not ship its dot directories |
| `_pkgdown.yml`, `pkgdown/` | read by pkgdown alone |
| `CRAN-SUBMISSION`, `.gitignore`, `CODEOWNERS`, `.github/ISSUE_TEMPLATE/`, `.github/PULL_REQUEST_TEMPLATE*`, `.github/dependabot.yml`, `.github/FUNDING.yml` | repository housekeeping: nothing builds, installs or checks it. `.gitignore` changes what git tracks, not what `R CMD build` ships — that is `.Rbuildignore`, which is code |
| `.github/workflows/*` other than the calling workflow's own file | changes another workflow, not this one. The caller's own file is code, so a CI change tests itself; it is found from `github.workflow_ref`, and if that cannot be read every workflow file counts as code |

Everything else runs, including files that look like documentation and are
not:

- `man/` — R CMD check validates the Rd and runs the examples.
- `vignettes/` — R CMD check rebuilds them.
- `R/` — a roxygen comment and the code under it are one file, and no path
  filter can tell an edit to one from an edit to the other.
- `tests/**/*.md` — testthat snapshots and fixtures are Markdown the tests
  read. So is anything under `fuzz/` or `inst/`, which is why Markdown counts
  only at the top level and in dot directories rather than anywhere.

A pull request is compared with its base from its first commit — the diff is
the whole pull request against the merge base, not the latest push — so once
a pull request changes any code, every later push to it runs in full, even
one that only fixes a README typo. A push to main is compared with the commit
it replaced.

When there is any doubt, everything runs. A new branch, a force-push, a
`workflow_dispatch` or `schedule` run, a failed API call, and a change of 300
files or more (where the compare API truncates without saying so) all run the
full workflow. The gated jobs test `!cancelled()` rather than the implicit
`success()`, so even the gate failing outright runs them: a bug in it can cost
runner time but cannot drop a check.

The gate is a `changes` job of about ten seconds at the top of each workflow.
It always runs, because it also resolves `profile` and reads the labels, and
it lists the changed files through the compare API, which needs only
`contents: read` — the pull request's file list would need `pull-requests:
read`, which a caller need not hold, and a reusable workflow asking for more
than its caller holds is a `startup_failure`. Its log lists every changed file
as `docs`, `meta` or `code`, and a skip says so in the job summary.

#### R-only changes

A change to R code runs everything, as code should. But some workflows never
read R: `fuzz.yml` compiles the C without it, and a package's
`tools/ci/platform.sh` often runs only a C test suite, on the macOS and
Windows runners a free account has fewest of. Such a workflow can say so:

```yaml
jobs:
  fuzz:
    uses: pedrobtz/r-actions/.github/workflows/fuzz.yml@v1
    with:
      skip-r-only: true
```

`fuzz.yml`, `platforms.yml` and `changes.yml` take `skip-r-only`, false by
default. With it, the workflow's jobs are skipped when every changed file is
under `R/`, `man/`, `vignettes/` or `tests/testthat` (or is `tests/testthat.R`),
beside whatever already counts as documentation or metadata. The gate then
reports `scope: r-only`. Anything else makes the change `code`: `src/`,
`fuzz/`, `tools/`, `inst/`, `configure`, a file elsewhere under `tests/`.

It is decided from the file list, not by a label, so nobody has to judge
whether a diff "cannot reach the C". A `full-ci` pull request runs the
workflow anyway, and `skip-docs-only: false` turns this rule off with the
others. Every other workflow still sees the same change as `code`:
`r-cmd-check`, the sanitizers and valgrind run the R suite, so they never
take the input.

Do not set it on a workflow whose checks read files under `tests/testthat`
(a fuzz corpus seeded from test fixtures, a C test that loads them), or on a
`platforms.yml` whose script installs the package or runs R.

#### Labels

A label on a pull request can ask for less, or for more:

| Label | Effect on the pull request's runs |
|---|---|
| `full-ci` | `profile: auto` resolves to `full`, so every check and leg runs, each within its [pull-request budget](#pull-request-budgets); overrides every label below |
| `ci:docs` | treated as a documentation-only change: every gated job is skipped, `r-cmd-check`'s included; outranks `ci:minimal` |
| `ci:minimal` | treated as a metadata change: r-cmd-check runs its `quick-runners` legs and every other gated job is skipped |
| `skip-ci:<workflow>` | every job in that workflow is skipped — `skip-ci:fuzz`, `skip-ci:valgrind`, `skip-ci:r-cmd-check`. The name is the reusable workflow's file name without `.yml`, or the `name` a caller gives `changes.yml` |

**Labels change pull request runs only.** The push to the default branch
after merge carries no labels and is classified by its files, so whatever a
label skipped still runs there — the same trade `profile: quick` already
makes. The skip shows in the gate's log and job summary, naming the label.
Labels apply even with `skip-docs-only: false`, which turns off the file rules
only: a label is a decision someone made about that pull request.

A label applied at creation (`gh pr create --label full-ci`) makes GitHub send
two events for the one commit, `opened` and `labeled`. Each caller then starts
twice, and the concurrency group cancels the first run
([#132](https://github.com/pedrobtz/r-actions/issues/132)). The cancelled run
can show as failed jobs with unexpanded names; the second run, on the same
commit, is the one that counts, so there is nothing to rerun. A label added
later starts a new run too, as long as the caller lists `labeled` and `unlabeled` in its
`pull_request` types; the concurrency group cancels the run it replaces.

The labels have to exist in the repository before they can be applied:

```sh
gh label create full-ci     --color B60205 --force --description "Run the full CI set on this pull request"
gh label create ci:docs     --color C5DEF5 --force --description "Documentation only: no checks on this pull request"
gh label create ci:minimal  --color 0E8A16 --force --description "One quick R CMD check on this pull request"
gh label create skip-ci:fuzz --color FBCA04 --force --description "Skip fuzz.yml on this pull request"
```

#### Lean pull requests

By default a pull request without a label runs every workflow's quick set,
which for a package with many callers is still a lot: one push started 30 jobs
in zutable, 53 in zuhttp and 59 in zukomp (measured 2026-12-31). Set the
repository variable `R_ACTIONS_PR_CI` to `lean` to turn that round:

| Event | What runs |
|---|---|
| a pull request opened, or pushed to | `r-cmd-check`'s `quick-runners`, one Linux R-release check by default |
| a documentation-only change | no checks |
| `full-ci` added | the full set, within the [pull-request budgets](#pull-request-budgets) |
| a push after that | the quick check again |
| a schedule, a manual run, a push to main | what they ran before |

**`full-ci` is spent by the next push.** Add it when the pull request is
ready. A push while it is on runs the quick check, and cancels a full run still
going. For another full run, remove the label and add it again. On every other
event the label counts, so a second label added during a full run does not
replace it with the quick check.

What it gives up: nothing but the quick check has to pass before a merge, so a
memory fault, or a failure on macOS or Windows only, can reach main and show in
the weekly run. Add `full-ci` to a change in C or C++ that you are unsure of.

Turn it on for one or more repositories, and create the label where it is
missing. Without `--apply` the script prints what it would change:

```sh
scripts/setup-pr-ci.sh OWNER/REPO [OWNER/REPO ...] --apply
scripts/setup-pr-ci.sh OWNER/REPO --off --apply     # back to the default
```

The callers need `labeled` in their `pull_request` types, as the examples have.
The variable reaches the gated workflows, `coverage.yml` and a package's own
jobs behind `changes.yml`. It does not reach `pkgdown.yml`, the other ungated
workflows, or a package's own ungated jobs. Coverage and pkgdown belong on main
only, `full-ci` or not: drop `pull_request` from a caller that still has it, as
the examples have. Each gate still takes a runner for a few seconds; a calling
job can [skip without one](#skipping-without-a-runner). The
[settle timer](#the-settle-timer-and-the-tier-gate) has nothing to delay here.

#### Private repositories

GitHub charges Actions minutes for private repositories only, against one
monthly allowance for the whole account, and refuses every private job once it
is spent. One package's full checks can spend it in a day. So in a private
repository every run is treated like a pull request labelled `ci:minimal`:
`r-cmd-check` runs its `quick-runners` legs, one Linux R-release check by
default, and every other gated job is skipped. `coverage.yml` is skipped too.
Changing the repository to public brings everything back, with no edit.

To run more in a private repository:

- the `full-ci` label, for one pull request;
- a manual run, for a whole workflow: `gh workflow run <caller> --ref main`;
- the repository variable `R_ACTIONS_PRIVATE_CI` set to `full`, for the
  behaviour of a public repository:
  `gh variable set R_ACTIONS_PRIVATE_CI --body full`.

What this does not cover: a package's own jobs that do not use `changes.yml`,
and the ungated workflows other than `coverage.yml`, `pkgdown.yml` among them.
Each gate also takes a runner for a few seconds, which GitHub bills as a full
minute. `coverage.yml` decides from the event alone, so if an event does not
say whether the repository is private, it runs.

#### Skipping without a runner

The gate is a job, so on its own it still takes a runner to decide that
nothing runs: twelve of them, one per workflow, for a pull request that
changes a README. A job's `if:` is evaluated by GitHub without a runner, and
a pull request's labels are in the event, so the caller can test the labels
there. A skipped calling job starts nothing, the reusable workflow's own
`changes` job included:

```yaml
jobs:
  sanitizers:
    # Decided without a runner; the gate inside repeats it for a caller
    # that does not.
    if: >-
      github.event_name != 'pull_request'
      || contains(github.event.pull_request.labels.*.name, 'full-ci')
      || !(contains(github.event.pull_request.labels.*.name, 'ci:docs')
        || contains(github.event.pull_request.labels.*.name, 'ci:minimal')
        || contains(github.event.pull_request.labels.*.name, 'skip-ci:sanitizers'))
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
```

Leave `ci:minimal` out of the `r-cmd-check` caller's test: that label still
runs its quick legs. The file rules still need the gate, and so a runner; a
documentation-only pull request with no label is classified as before.

On a package's own `changes` job the same `if:` works, with one more term in
every job that needs it. A skipped `changes` has empty outputs, so
`docs-only != 'true'` alone would run its dependents on exactly the pull
requests the label skipped:

```yaml
  fuzz:
    needs: changes
    if: ${{ !cancelled() && needs.changes.result != 'skipped' && needs.changes.outputs.docs-only != 'true' }}
```

`assurance.yml`'s gating step fails a dependent of a label-gated `changes`
that leaves that term out.

#### The gate for a package's own workflows

A workflow that is not in r-actions — a package's own fuzz job, an ABI probe
— can make the same decision by calling `changes.yml` and gating its jobs on
the outputs, instead of a hand-written `paths-ignore` list that follows none
of the labels and drifts from the rules above:

```yaml
jobs:
  changes:
    uses: pedrobtz/r-actions/.github/workflows/changes.yml@v1
    with:
      name: fuzz            # answers to skip-ci:fuzz
  fuzz:
    needs: changes
    if: ${{ !cancelled() && needs.changes.outputs.docs-only != 'true' }}
```

It needs only `contents: read`. Its outputs are `docs-only`, `scope`
(`docs`, `metadata`, `r-only` with `skip-r-only: true`, or `code`) and
`profile` (`quick` or `full`, from its
`profile` input, which takes `auto`).

It is on by default, so every caller gets it when `v1` moves. To always run:

```yaml
    with:
      skip-docs-only: false
```

Each workflow carries its own copy of the job, inline for the reason
sanitizers.yml gives for not factoring out a composite action.
`tests/lint-workflows.py` keeps the copies identical, fails on a job not
wired to the gate, and fails on a new reusable workflow that is not declared
either gated or deliberately ungated.

### R CMD check

Copy [`examples/r-cmd-check.yml`](examples/r-cmd-check.yml) into your package
as `.github/workflows/R-CMD-check.yml`, replacing the r-lib/actions template:

```yaml
on:
  # No `push:`: see "Pushes to main".
  # `labeled`/`unlabeled` so that adding or removing a CI label (`full-ci`,
  # `ci:minimal`, `skip-ci:<workflow>`) reruns it.
  pull_request:
    types: [opened, synchronize, reopened, labeled, unlabeled]
  # The full set runs weekly and on demand:
  # `gh workflow run R-CMD-check.yml --ref main`.
  schedule:
    - cron: "17 4 * * 1"
  workflow_dispatch:

name: R-CMD-check

permissions: read-all

# A new push to a pull request cancels the run it supersedes. Pushes to main
# get a group of their own, so every merge is checked and none is cancelled.
concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: true

jobs:
  R-CMD-check:
    uses: pedrobtz/r-actions/.github/workflows/r-cmd-check.yml@v1
    with:
      # Quick on pull requests and on pushes to main. Full on the weekly
      # schedule, on a manual dispatch, and on a pull request labelled
      # `full-ci`.
      profile: auto
```

Keep the file name your badge already points at — the workflow's own `name:`
is what the UI shows, and the caller's file name is what the badge URL uses.

### Coverage

Copy [`examples/coverage.yml`](examples/coverage.yml) into your package as
`.github/workflows/coverage.yml`. It measures main only, weekly and on demand
rather than on every push to it ("Pushes to main"), and no pull request. A
`fail-under` floor that no longer holds therefore shows on main:

```yaml
on:
  schedule:
    - cron: "29 2 * * 6"
  workflow_dispatch:

name: coverage

jobs:
  coverage:
    uses: pedrobtz/r-actions/.github/workflows/coverage.yml@v1
    permissions:
      contents: write
```

### Watching a vendored library

Copy [`examples/vendor-upstream.yml`](examples/vendor-upstream.yml) into your
package as `.github/workflows/vendor-upstream.yml` and point it at the
upstream repository.

### Watching CRAN's checks

Copy [`examples/cran-checks.yml`](examples/cran-checks.yml) into your package
as `.github/workflows/cran-checks.yml`, with a minute of its own in the cron
line. It is harmless before the first release: a package not on CRAN passes
quietly, and with no `CRAN-SUBMISSION` the close-out has nothing to do.

### Testing reverse dependencies

Copy [`examples/revdep.yml`](examples/revdep.yml) into your package as
`.github/workflows/revdep.yml`, list the consumers in
`tools/revdep/consumers.txt`, and adjust its `paths` to what consumers
compile.

### Run all native checks together

Copy [`examples/native-checks.yml`](examples/native-checks.yml) into your
package as `.github/workflows/native-checks.yml`:

```yaml
on:
  # No `push:`: see "Pushes to main".
  pull_request:
    types: [opened, synchronize, reopened, labeled, unlabeled]
  # The full set runs weekly and on demand:
  # `gh workflow run native-checks.yml --ref main`.
  schedule:
    - cron: "47 4 * * 1"
  workflow_dispatch:

name: native-checks

concurrency:
  group: ${{ github.workflow }}-${{ github.event.pull_request.number || github.run_id }}
  cancel-in-progress: true

# `profile` goes to the three workflows it changes: quick skips the asan
# containers, valgrind and cran-special. lto, rchk and analyzers take minutes
# either way and run on every pull request push. gctorture has its own caller,
# gctorture.yml, with step 100 on a schedule.
jobs:
  sanitizers:
    uses: pedrobtz/r-actions/.github/workflows/sanitizers.yml@v1
    with:
      asan: true
      profile: auto

  valgrind:
    uses: pedrobtz/r-actions/.github/workflows/valgrind.yml@v1
    with:
      profile: auto

  lto:
    uses: pedrobtz/r-actions/.github/workflows/lto.yml@v1

  rchk:
    uses: pedrobtz/r-actions/.github/workflows/rchk.yml@v1

  analyzers:
    uses: pedrobtz/r-actions/.github/workflows/analyzers.yml@v1

  cran-special:
    uses: pedrobtz/r-actions/.github/workflows/cran-special.yml@v1
    with:
      profile: auto
```

All six jobs appear under a single workflow run in the GitHub UI and execute
in parallel.

A package whose `R-CMD-check.yaml` sets `allowed-warnings` gives the same list
to `sanitizers`, `valgrind`, `lto` and `cran-special` here; each of them runs
`R CMD check` with `error_on = "warning"` too, and fails on a warning it was
not told about.

Copy [`examples/gctorture.yml`](examples/gctorture.yml) as well, as
`.github/workflows/gctorture.yml`. It runs gctorture at the wide step under a
10-minute budget on every push, and at step 100 on a schedule that files an
issue when it fails; see [Wide on pull requests, step 100 on a schedule](#wide-on-pull-requests-step-100-on-a-schedule).

### Run a subset

Drop any jobs you don't need. For example, a package with no C/C++ code only
needs `gctorture`:

```yaml
on:
  # No `push:`: see "Pushes to main".
  pull_request:

name: native-checks

jobs:
  gctorture:
    uses: pedrobtz/r-actions/.github/workflows/gctorture.yml@v1
```

## References

CRAN pages that define what these workflows reproduce.

- [Check flavors](https://cran.r-project.org/web/checks/check_flavors.html) —
  the platforms, compilers and R versions of CRAN's regular checks.
- [Check issue kinds](https://cran.r-project.org/web/checks/check_issue_kinds.html)
  — the "Additional issues" CRAN reports beyond the regular flavors, such as
  ASAN, UBSAN, valgrind, rchk, LTO, `noLD`, `M1mac` and `musl`, each linking
  to the packages currently affected.
- [memtests README](https://www.stats.ox.ac.uk/pub/bdr/memtests/README.txt) —
  the exact configuration of CRAN's memory-access checks.
