#!/usr/bin/env bash
# pkgdown.yml's remove-agent-pages step against a scripted pages branch:
# both the page an earlier deploy made of an excluded file (CLAUDE.html) and
# pkgdown's Markdown twin of it (CLAUDE.md, the agent file's text verbatim)
# are deleted, and nothing else is. Missing the twin left CLAUDE.md online on
# five packages' sites.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

python3 - "$root/.github/workflows/pkgdown.yml" "$work/step.sh" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = next(s for s in wf["jobs"]["pkgdown"]["steps"]
            if s.get("id") == "remove-agent-pages")
open(sys.argv[2], "w").write(step["run"])
PY

# A fake `gh api`: files on the branch are files in $work/branch. A GET of
# contents/<path> prints a sha when the file exists and fails when it does
# not; a DELETE removes it and logs the path.
mkdir -p "$work/bin" "$work/branch"
cat > "$work/bin/gh" <<'G'
#!/usr/bin/env bash
method=GET
for a in "$@"; do [ "$prev" = "-X" ] && method=$a; prev=$a; done
path=$(printf '%s\n' "$@" | grep -m1 '/contents/' | sed -E 's#.*/contents/##; s#\?.*##')
f="$BRANCH_DIR/$path"
if [ "$method" = DELETE ]; then
  rm -- "$f" && echo "$path" >> "$BRANCH_DIR/../deleted"
else
  [ -e "$f" ] && echo "sha-$path"
fi
G
chmod +x "$work/bin/gh"

for f in CLAUDE.html CLAUDE.md AGENTS.html index.html index.md NEWS.md; do
  : > "$work/branch/$f"
done

PATH="$work/bin:$PATH" BRANCH_DIR="$work/branch" GITHUB_REPOSITORY=o/r \
  BRANCH=gh-pages GH_TOKEN=x EXCLUDE=$'CLAUDE.md\nAGENTS.md\n' \
  bash "$work/step.sh" > "$work/log" 2>&1

failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$work/log"; failed=1; fi; }
check "CLAUDE.html is deleted"          '[ ! -e "$work/branch/CLAUDE.html" ]'
check "its Markdown twin CLAUDE.md too" '[ ! -e "$work/branch/CLAUDE.md" ]'
check "AGENTS.html is deleted"          '[ ! -e "$work/branch/AGENTS.html" ]'
check "a missing AGENTS.md is no error" 'grep -qx "Removed AGENTS.html from gh-pages" "$work/log"'
check "the site's own pages stay"       '[ -e "$work/branch/index.html" ] && [ -e "$work/branch/index.md" ] && [ -e "$work/branch/NEWS.md" ]'
check "exactly three deletions"         '[ "$(wc -l < "$work/deleted")" -eq 3 ]'
exit "$failed"
