#!/usr/bin/env bash
# r-cmd-check.yml's "Record the toolchain" step on the runners. On Windows
# before R 4.2, Rscript cuts an -e argument holding double quotes short, so
# the step failed with "unexpected end of input" before the package was
# built, on every package with a Windows R 4.1 leg (#140). The Rscript stub
# below fails the same way on any argument holding a double quote, and
# otherwise hands over to the real Rscript, which must print the user
# Makevars R will read.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"

python3 - "$root/.github/workflows/r-cmd-check.yml" "$work/step.sh" <<'PY'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = next(s for s in wf["jobs"]["runners"]["steps"] if s.get("id") == "toolchain")
open(sys.argv[2], "w").write(step["run"])
PY

real=$(command -v Rscript)
cat > "$work/bin/Rscript" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do
  case "\$a" in *'"'*) echo 'Error: unexpected end of input' >&2; exit 1 ;; esac
done
exec "$real" "\$@"
EOF
chmod +x "$work/bin/Rscript"

printf 'CFLAGS += -Wall -pedantic\n' > "$work/Makevars-cran"
mkdir -p "$work/tmp"

failed=0
if out=$(cd "$work" && PATH="$work/bin:$PATH" RUNNER_TEMP="$work/tmp" \
      R_MAKEVARS_USER="$work/Makevars-cran" bash -e -o pipefail step.sh 2>&1); then
  echo "ok   the step succeeds when Rscript rejects double quotes in arguments"
else
  echo "FAIL the step fails when Rscript rejects double quotes in arguments"
  printf '%s\n' "$out"; failed=1
fi
case "$out" in
  *"--- user Makevars: $work/Makevars-cran ---"*"CFLAGS += -Wall -pedantic"*)
    echo "ok   the user Makevars is printed with its contents" ;;
  *) echo "FAIL the user Makevars is not printed"; printf '%s\n' "$out"; failed=1 ;;
esac
exit "$failed"
