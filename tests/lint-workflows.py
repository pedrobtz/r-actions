#!/usr/bin/env python3
"""Invariants for the reusable workflows in this repository.

Both of these were real failures, found by a consuming package rather than
here, which is the reason this file exists.
"""

import pathlib
import re
import sys

import yaml

WORKFLOWS = pathlib.Path(".github/workflows")

# Workflows that legitimately write through the token, with the scopes each
# one needs. Anything else must be read-only.
WRITERS = {
    "ci-label.yml": {"actions": "read", "issues": "write"},
    "ci-minutes.yml": {"issues": "write"},
    "coverage.yml": {"contents": "write"},
    "cran-accepted.yml": {"contents": "write", "pull-requests": "write", "issues": "write"},
    "cran-checks.yml": {"issues": "write"},
    "cran-release.yml": {"contents": "write", "pull-requests": "write"},
    "mutation-review.yml": {"pull-requests": "write"},
    "pkgdown.yml": {"contents": "write"},
    "release.yml": {"contents": "write"},
    "report.yml": {"issues": "write"},
    "vendor-upstream.yml": {"contents": "read", "issues": "write"},
}

# Workflows whose jobs a documentation-only change skips, through an identical
# `changes` job in each, and the reusable workflows that deliberately run
# anyway. A new reusable workflow must be put in one or the other.
GATED = {
    "alloc-failure.yml", "analyzers.yml", "arch.yml", "changes.yml", "cran-special.yml",
    "exchange.yml", "fuzz.yml", "gctorture.yml", "lto.yml", "mutation.yml", "platforms.yml", "r-cmd-check.yml",
    "r-mutation.yml", "rchk.yml",
    "sanitizers.yml", "threadcheck.yml", "valgrind.yml",
}
UNGATED = {
    "assurance.yml": "the file it checks is Markdown under a dot directory, which the gate calls documentation",
    "ci-label.yml": "it runs after another workflow completes on the default branch, where there is no diff",
    "ci-minutes.yml": "it runs on a schedule, over other repositories",
    "cran-accepted.yml": "it runs on a schedule, where there is no diff",
    "cran-checks.yml": "it runs on a schedule, where there is no diff",
    "cran-release.yml": "it runs on a push that changes CRAN-SUBMISSION, never on a diff of code",
    "mutation-review.yml": "it runs after the mutation jobs, on their results; those carry the gate",
    "coverage.yml": "its job summary and badge are wanted on every change",
    "pkgdown.yml": "it builds the documentation, so a documentation-only change is the one it must run on",
    "report.yml": "it runs after another job, on that job's result, not on a diff",
    "revdep.yml": "callers trigger it on the paths consumers see, and on a schedule",
    "vendor.yml": "it matches its own paths and takes seconds",
    "vendor-upstream.yml": "it runs on a schedule, where there is no diff",
}
GATE = "${{ !cancelled() && needs.changes.outputs.docs-only != 'true'"

# The jobs that also run on a `metadata` change (DESCRIPTION, README.Rmd), so
# that one still gets a check. Any other job using this gate would run the
# full set on a version bump, which is what the scope exists to prevent.
METADATA_GATED = {("r-cmd-check.yml", "runners")}
METADATA_GATE = ("${{ !cancelled() && (needs.changes.outputs.docs-only != 'true' "
                 "|| needs.changes.outputs.scope == 'metadata')")

# Packages come from Posit's mirror (P3M) in every job. cloud.r-project.org may
# only be what a failed download falls back to: on 30 December 2026 it answered
# 404 for packages it had (#106, pedrobtz/zuray#35). setup-r uses P3M by itself.
P3M = "https://packagemanager.posit.co/cran/"
OTHER_MIRROR = re.compile(r"https?://(?:cloud\.r-project\.org|cran\.rstudio\.com|cran\.r-project\.org/src)")
INSTALLS = re.compile(r"\binstall\.packages\(|\binstall_deps\(|\bpak::\w*install|\bpkg_install\(")


def without_comments(script):
    return "\n".join(l for l in script.split("\n") if not l.lstrip().startswith("#"))


def mirror_problem(script, has_setup_r):
    """Why `script` breaks the mirror rule, or None."""
    script = without_comments(script)
    # A tarball that is there already comes from no repository.
    installs = INSTALLS.search(re.sub(r"install\.packages\([^()]*repos = NULL\)", "", script))
    first, other = script.find(P3M), OTHER_MIRROR.search(script)
    if other and (first < 0 or other.start() < first):
        return "takes packages from another mirror before P3M"
    if installs and first < 0 and not has_setup_r:
        return "installs packages without naming P3M, in a job without setup-r"
    return None


# A job on a runner checks the Ubuntu mirror's speed before its first use of
# apt (README, "A slow Ubuntu mirror"). setup-r installs four packages with
# apt itself. A container has its own mirror, and no such list.
MIRROR_STEP = "apt-mirror"

# DESCRIPTION's Additional_repositories reach pak only through this step, so
# every job that installs the package's dependencies has it first (#162).
REPOS_STEP = "extra-repos"
INSTALLS = re.compile(r"local_install_deps\(|remotes::install_deps\(")
APT = re.compile(r"^\s*(?:sudo\s+)?(?:\w+=\S+\s+)*apt-get\s", re.M)


def uses_apt(step):
    return "/setup-r@" in str(step.get("uses", "")) \
        or APT.search(without_comments(str(step.get("run", "")))) is not None


# The longest an artifact may be kept, in days.
RETENTION_DAYS = 7

# The settle timer and the tier gate (README, "The settle timer and the tier
# gate"). Every job a gated workflow runs beside `changes` waits in the
# settle environment on a settled push; a job without it would run at once on
# every push and defeat the timer for its whole workflow, and nothing would
# fail. The tier gate is the one check a ruleset requires, so a job missing
# from its `needs` could fail without blocking a merge.
SETTLE_DEFAULT = "ci-settle"
SETTLE_NAME = ("needs.changes.outputs.settle == 'true'", "inputs.settle-environment")
TIER_GATE = "tier-gate"

failures = []
changes_jobs = {}
tier_gate_steps = {}
mirror_steps = {}
repos_steps = {}


def fail(workflow, message):
    failures.append(f"{workflow}: {message}")


def check_gate(name, doc, call):
    """The skip-docs-only input, the `changes` job, and every job wired to it.

    A job missing `needs: changes` runs on documentation changes, which is
    only wasteful; one with `needs` but the plain implicit `success()` is
    skipped whenever the gate itself fails, which drops real checks. Both are
    one forgotten line in a copy of a copy, so they are checked here.
    """
    inputs = (call or {}).get("inputs") or {}
    spec = inputs.get("skip-docs-only")
    if not isinstance(spec, dict) or spec.get("type") != "boolean" \
            or spec.get("default") is not True:
        fail(name, "needs a `skip-docs-only` boolean input defaulting to true")

    jobs = doc["jobs"]
    if "changes" not in jobs:
        fail(name, "is gated but has no `changes` job")
        return
    changes_jobs[name] = jobs["changes"]

    # The `changes` job is identical everywhere, so what differs -- the name
    # in its `skip-ci:<name>` label, and the profile it resolves -- comes in
    # through the workflow-level env. A copy pasted from another workflow
    # with the env left as it was would answer to the other workflow's label.
    env = doc.get("env") or {}
    want = "${{ inputs.name }}" if name == "changes.yml" else name.removesuffix(".yml")
    if env.get("R_ACTIONS_WORKFLOW") != want:
        fail(name, f"needs `env: R_ACTIONS_WORKFLOW: {want}`, the name its "
                   f"`skip-ci:` label uses")
    if "profile" in inputs:
        if env.get("R_ACTIONS_PROFILE") != "${{ inputs.profile }}":
            fail(name, "has a `profile` input, so needs `env: "
                       "R_ACTIONS_PROFILE: ${{ inputs.profile }}` for the "
                       "`changes` job to resolve")
        # Jobs read the resolved profile; the raw input does not know `auto`.
        for job, body in jobs.items():
            if job != "changes" and "inputs.profile" in yaml.safe_dump(body):
                fail(name, f"job `{job}` reads `inputs.profile`; use "
                           f"`needs.changes.outputs.profile`, which resolves "
                           f"`auto` and the `full-ci` label")
    elif "R_ACTIONS_PROFILE" in env:
        fail(name, "sets R_ACTIONS_PROFILE but has no `profile` input")
    # The follow-up legs come from the quick matrices, which the identical
    # `changes` job can only read through the workflow-level env.
    for key, var in (("quick-runners", "R_ACTIONS_QUICK_RUNNERS"),
                     ("quick-containers", "R_ACTIONS_QUICK_CONTAINERS")):
        if key in inputs and env.get(var) != "${{ inputs.%s }}" % key:
            fail(name, f"has a `{key}` input, so needs `env: {var}: "
                       f"${{{{ inputs.{key} }}}}` for its follow-up legs")

    if name != "changes.yml":
        check_tier_gate(name, jobs, inputs)

    for job, body in jobs.items():
        if job in ("changes", TIER_GATE) or not isinstance(body, dict):
            continue
        needs = body.get("needs")
        needs = [needs] if isinstance(needs, str) else (needs or [])
        if "changes" not in needs:
            fail(name, f"job `{job}` does not `needs: changes`")
        gate = METADATA_GATE if (name, job) in METADATA_GATED else GATE
        if not str(body.get("if", "")).startswith(gate):
            fail(name, f"job `{job}` must start its `if:` with `{gate}`, "
                       f"so a failed or skipped gate runs it")


def check_tier_gate(name, jobs, inputs):
    """The settle environment on every job, and the tier gate over them all."""
    spec = inputs.get("settle-environment")
    if not isinstance(spec, dict) or spec.get("type") != "string" \
            or spec.get("default") != SETTLE_DEFAULT:
        fail(name, f"needs a `settle-environment` string input defaulting "
                   f"to `{SETTLE_DEFAULT}`")
    heavy = [j for j in jobs if j not in ("changes", TIER_GATE)]
    for job in heavy:
        env = (jobs[job] or {}).get("environment")
        if not isinstance(env, dict) or env.get("deployment") is not False \
                or not all(part in str(env.get("name", "")) for part in SETTLE_NAME):
            fail(name, f"job `{job}` must wait in the settle environment: "
                       f"`environment: {{name: ${{{{ {SETTLE_NAME[0]} && "
                       f"{SETTLE_NAME[1]} || '' }}}}, deployment: false}}`")
    gate = jobs.get(TIER_GATE)
    if not isinstance(gate, dict):
        fail(name, f"has no `{TIER_GATE}` job; every gated workflow ends "
                   f"with one, for a ruleset to require")
        return
    needs = gate.get("needs")
    needs = [needs] if isinstance(needs, str) else (needs or [])
    missing = sorted(set(["changes"] + heavy) - set(needs))
    if missing:
        fail(name, f"`{TIER_GATE}` does not need {', '.join(missing)}; a "
                   f"failure there would not block a merge")
    if gate.get("name") != "tier gate":
        fail(name, f"`{TIER_GATE}` must be named `tier gate`: rulesets "
                   f"require `<caller job> / tier gate`")
    if str(gate.get("if", "")).strip() != "always()":
        fail(name, f"`{TIER_GATE}` must run `if: always()`; skipped, it "
                   f"would count as passed")
    if "environment" in gate:
        fail(name, f"`{TIER_GATE}` must not wait in the settle environment")
    tier_gate_steps[name] = gate.get("steps")


RANK = {"none": 0, "read": 1, "write": 2}


def permissions_of(doc):
    """Top-level permissions, or the widest scope any single job asks for.

    Declaring scopes per job is stricter than declaring them once at the top,
    so a workflow that does it -- coverage.yml gives its badge job `write` and
    the other two `read` -- is summarised by the widest value per scope. Taking
    the last job's value instead would report whichever job happened to sort
    last, which is how the first version of this check accused coverage.yml of
    being read-only.

    Top-level and job-level blocks are both read. Returning the top-level
    block alone let a job add `contents: write` under a workflow-wide
    `contents: read` without this check ever seeing it.
    """
    top = doc.get("permissions")
    if top is not None and not isinstance(top, dict):
        return top

    widest = dict(top or {})
    for job in (doc.get("jobs") or {}).values():
        if not isinstance(job, dict) or "permissions" not in job:
            continue
        perms = job["permissions"]
        if not isinstance(perms, dict):
            return perms
        for scope, value in perms.items():
            if RANK.get(value, 0) >= RANK.get(widest.get(scope), -1):
                widest[scope] = value
    return widest if (top is not None or widest) else None


for path in sorted(WORKFLOWS.glob("*.yml")):
    name = path.name

    try:
        doc = yaml.safe_load(path.read_text())
    except yaml.YAMLError as exc:
        fail(name, f"does not parse: {exc}")
        continue

    if not isinstance(doc, dict) or not doc.get("jobs"):
        fail(name, "declares no jobs")
        continue

    # Cancelling superseded runs belongs to the caller. In a called workflow
    # `github.workflow` and `github.ref` are the caller's, so the usual group
    # expression here names the caller's own group -- which GitHub cancels as
    # a deadlock -- and the group of every sibling call in the same file, so
    # native-checks' six calls would cancel one another.
    # PyYAML reads the bare key `on` as the boolean True.
    triggers = doc.get("on", doc.get(True))
    if isinstance(triggers, dict) and "workflow_call" in triggers:
        where = ["the workflow"] if "concurrency" in doc else []
        where += [f"job `{j}`" for j, body in doc["jobs"].items()
                  if isinstance(body, dict) and "concurrency" in body]
        if where:
            fail(name, f"declares `concurrency` on {', '.join(where)}; a "
                       f"reusable workflow shares the caller's group names, "
                       f"so put it in the caller")

        if name in GATED:
            check_gate(name, doc, triggers["workflow_call"])
        elif name not in UNGATED:
            fail(name, "is in neither GATED nor UNGATED; decide whether a "
                       "documentation-only change should skip it")

    for job, body in doc["jobs"].items():
        steps = (body or {}).get("steps") or []
        setups = [s for s in steps if "/setup-r@" in str(s.get("uses", ""))]
        for step in setups:
            with_ = step.get("with") or {}
            if str(with_.get("use-public-rspm", "true")).lower() == "false" or "cran" in with_:
                fail(name, f"job `{job}` sets up R without P3M; drop "
                           f"`use-public-rspm: false` and `cran`")
        for step in steps:
            problem = mirror_problem(str(step.get("run", "")), bool(setups))
            if problem:
                fail(name, f"job `{job}`, step `{step.get('name')}`, {problem}")
        if isinstance(triggers, dict) and "workflow_call" in triggers and "container" not in body:
            first = next((i for i, s in enumerate(steps) if uses_apt(s)), None)
            probe = next((i for i, s in enumerate(steps) if s.get("id") == MIRROR_STEP), None)
            if probe is not None:
                mirror_steps[f"{name} {job}"] = steps[probe]
            if first is not None and (probe is None or probe > first):
                fail(name, f"job `{job}` uses apt before a step with the id "
                           f"`{MIRROR_STEP}`; copy it from another workflow")
        if isinstance(triggers, dict) and "workflow_call" in triggers:
            at = next((i for i, s in enumerate(steps) if s.get("id") == REPOS_STEP), None)
            if at is not None:
                # Its `if:` follows the job; the script is the same everywhere.
                repos_steps[f"{name} {job}"] = {k: v for k, v in steps[at].items() if k != "if"}
            first = next((i for i, s in enumerate(steps)
                          if "/setup-r-dependencies@" in str(s.get("uses", ""))
                          or INSTALLS.search(without_comments(str(s.get("run", ""))))), None)
            if first is not None and (at is None or at > first):
                fail(name, f"job `{job}` installs dependencies before a step with the id "
                           f"`{REPOS_STEP}`; copy it from another workflow")
    if isinstance(triggers, dict):
        for key, spec in ((triggers.get("workflow_call") or {}).get("inputs") or {}).items():
            # A default runs where the caller's image is, so there is no setup-r.
            problem = mirror_problem(str(spec.get("default", "")), False)
            if problem:
                fail(name, f"the default of input `{key}` {problem}")

    # Artifacts count against the account's Actions storage, 0.5 GB on the
    # free plan, and default to 90 days. A check directory uploaded on every
    # green run filled it across the portfolio in November 2026. Every upload
    # sets a short retention, and a whole check directory goes up on failure
    # only, when someone will read it.
    for job, body in doc["jobs"].items():
        for step in (body or {}).get("steps") or [] if isinstance(body, dict) else []:
            if not str(step.get("uses", "")).startswith("actions/upload-artifact@"):
                continue
            with_ = step.get("with") or {}
            days = with_.get("retention-days")
            if not isinstance(days, int) or days > RETENTION_DAYS:
                fail(name, f"job `{job}` uploads `{with_.get('name')}` without "
                           f"`retention-days` of at most {RETENTION_DAYS}")
            paths = str(with_.get("path", ""))
            whole = paths.strip() == "check" or ".Rcheck" in paths
            if whole and "always()" in str(step.get("if", "")):
                fail(name, f"job `{job}` uploads a whole check directory, "
                           f"`{with_.get('name')}`, on `always()`; use `failure()`")
            # An artifact is a diagnostic for a person to read. (The one
            # exception is exchange.yml, whose second job reads the first's
            # and fails by name on one that did not arrive.) When the storage quota is full the upload fails, and
            # on 2026-11-15 nine of pedrobtz/zumir#51's checks went red that
            # way, every check itself having passed. The job's verdict is
            # the check's; the upload's own error stays as an annotation.
            if step.get("continue-on-error") is not True:
                fail(name, f"job `{job}` uploads `{with_.get('name')}` without "
                           f"`continue-on-error: true`; a full artifact quota "
                           f"would fail a check that passed")

    perms = permissions_of(doc)

    # A reusable workflow cannot be granted more than its caller holds, and a
    # repository's default GITHUB_TOKEN permission is `read`. Asking for
    # `read-all` therefore rejects every caller that does not declare
    # permissions of its own -- as `startup_failure`, two seconds in, with no
    # jobs, no annotation and no log to read. It looks like an outage.
    if perms == "read-all":
        fail(name, "declares `permissions: read-all`, which breaks callers "
                   "that do not declare permissions of their own; name the "
                   "scopes it uses instead")
        continue

    if perms is None:
        fail(name, "declares no permissions; say what it needs explicitly")
        continue

    if not isinstance(perms, dict):
        fail(name, f"declares permissions as {perms!r}; use a scope mapping")
        continue

    expected = WRITERS.get(name)
    if expected is None:
        writes = sorted(s for s, v in perms.items() if v == "write")
        if writes:
            fail(name, f"asks for write on {', '.join(writes)} but is not "
                       f"listed in WRITERS; add it there if that is intended")
    elif perms != expected:
        fail(name, f"permissions {perms} do not match the declared "
                   f"expectation {expected}")

for name in sorted((GATED | set(UNGATED)) - {p.name for p in WORKFLOWS.glob("*.yml")}):
    fail(name, "is listed in GATED or UNGATED but does not exist")

# The copies must not drift: a fix made to one gate and not the others is
# exactly the kind of difference nobody notices until it matters.
if changes_jobs:
    reference, body = min(changes_jobs.items())
    for name, other in sorted(changes_jobs.items()):
        if other != body:
            fail(name, f"its `changes` job differs from {reference}'s; keep "
                       f"every copy identical")

if tier_gate_steps:
    reference, steps = min(tier_gate_steps.items())
    for name, other in sorted(tier_gate_steps.items()):
        if other != steps:
            fail(name, f"its `{TIER_GATE}` steps differ from {reference}'s; "
                       f"keep every copy identical")

if mirror_steps:
    reference, step = min(mirror_steps.items())
    for where, other in sorted(mirror_steps.items()):
        if other != step:
            fail(where, f"its `{MIRROR_STEP}` step differs from {reference}'s; "
                        f"keep every copy identical")

if repos_steps:
    reference, step = min(repos_steps.items())
    for where, other in sorted(repos_steps.items()):
        if other != step:
            fail(where, f"its `{REPOS_STEP}` step differs from {reference}'s; "
                        f"keep every copy identical")

if failures:
    print("Workflow invariants violated:\n", file=sys.stderr)
    for f in failures:
        print(f"  - {f}", file=sys.stderr)
    sys.exit(1)

count = len(list(WORKFLOWS.glob("*.yml")))
print(f"{count} workflows: permissions are explicit, least-privilege and match WRITERS; no reusable workflow declares concurrency; "
      f"{len(changes_jobs)} carry an identical, fully wired docs-only gate; "
      f"{len(tier_gate_steps)} wait in the settle environment and end with a complete tier gate; "
      f"{len(mirror_steps)} jobs check the Ubuntu mirror before they use apt; "
      f"{len(repos_steps)} read DESCRIPTION's Additional_repositories before they install.")
