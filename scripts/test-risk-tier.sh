#!/usr/bin/env bash
# Behaviour tests for scripts/risk-tier.sh. ShellCheck covers this file.
# Offline: paths are arguments, never files that get opened.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
check="$here/risk-tier.sh"
fail() { echo "FAIL: $*" >&2; exit 1; }

[[ -x "$check" ]] || fail "risk-tier.sh is not executable"
read -r shebang < "$check"
[[ "$shebang" == "#!/usr/bin/env bash" ]] || fail "shebang is [$shebang]"

# The header is the contract: advisory only, and the rules come from this
# checkout rather than from whatever the pull request contains.
needles=(
  "Advisory ordering only. It never merges, never labels factory:merge, and never skips review."
  "The tier is computed from the factory's own checkout of the default branch, not from files in the pull request."
)
for needle in "${needles[@]}"; do
  grep -Fq "$needle" "$check" || fail "header is missing: $needle"
done
echo "ok: header states the tier is advisory and comes from this checkout"

nul_join() { printf '%s\0' "$@"; }

# Exactly one tier word, nothing on stderr.
tier() {
  local out err raw lines
  err=$(mktemp)
  raw=$(mktemp)
  nul_join "$@" | "$check" > "$raw" 2> "$err" || fail "exit $? for: $*"
  [[ ! -s "$err" ]] || fail "stderr is not empty for [$*]: $(cat "$err")"
  lines=$(wc -l < "$raw" | tr -d ' ')
  [[ "$lines" == "1" ]] || fail "expected one line for [$*], got $lines: $(cat "$raw")"
  out=$(cat "$raw")
  rm -f "$err" "$raw"
  case "$out" in
    low|medium|high) ;;
    *) fail "not a tier word for [$*]: $out" ;;
  esac
  printf '%s\n' "$out"
}

raw_tier() {
  # raw_tier reads the already-NUL-delimited file in $1.
  local out err raw lines
  err=$(mktemp)
  raw=$(mktemp)
  "$check" < "$1" > "$raw" 2> "$err" || fail "exit $? reading $1"
  [[ ! -s "$err" ]] || fail "stderr is not empty: $(cat "$err")"
  lines=$(wc -l < "$raw" | tr -d ' ')
  [[ "$lines" == "1" ]] || fail "expected one line, got $lines: $(cat "$raw")"
  out=$(cat "$raw")
  rm -f "$err" "$raw"
  printf '%s\n' "$out"
}

got=$(tier "metrics/2026-11-30.md")
[[ "$got" == "low" ]] || fail "only metrics/*.md should be low, got: $got"
echo "ok: only metrics/*.md is low"

got=$(tier "audits/2026-11-12.md" "postmortems/TEMPLATE.md" "docs/runbooks/local-watcher.md" "CHANGELOG.md")
[[ "$got" == "low" ]] || fail "low trees together should be low, got: $got"
echo "ok: audits, postmortems, docs and CHANGELOG.md are low"

got=$(tier "metrics/2026-11-30.md" "scripts/watcher/watch.sh")
[[ "$got" == "high" ]] || fail "metrics plus scripts/watcher/watch.sh should be high, got: $got"
echo "ok: a metrics file plus scripts/watcher/watch.sh is high"

got=$(tier "docs/guide.md" ".github/workflows/x.yml")
[[ "$got" == "high" ]] || fail "docs plus a workflow should be high, got: $got"
echo "ok: a docs file plus .github/workflows/x.yml is high"

got=$(tier "agents/roles/reviewer.md")
[[ "$got" == "high" ]] || fail "agents/roles should be high, got: $got"
echo "ok: a path under agents/roles/ is high"

got=$(tier "README.md")
[[ "$got" == "medium" ]] || fail "root README.md should be medium, got: $got"
echo "ok: README.md at the repo root is medium"

empty=$(mktemp)
got=$(raw_tier "$empty")
rm -f "$empty"
[[ "$got" == "medium" ]] || fail "an empty list should be medium, got: $got"
echo "ok: an empty list is medium"

# A space and a non-ASCII path, NUL-delimited the way git diff -z emits
# them, so neither quoting nor the space splits a record.
got=$(tier "metrics/week notes.md" "docs/café.md")
[[ "$got" == "low" ]] || fail "space and non-ASCII low paths should stay low, got: $got"
got=$(tier "docs/café notes.md")
[[ "$got" == "low" ]] || fail "one path with a space and non-ASCII should be low, got: $got"
got=$(tier "my file.md")
[[ "$got" == "medium" ]] || fail "a root path with a space should be medium, got: $got"
got=$(tier "scripts/watcher/my watch.sh")
[[ "$got" == "high" ]] || fail "a watcher path with a space should be high, got: $got"
got=$(tier "agents/roles/révision.md")
[[ "$got" == "high" ]] || fail "a non-ASCII agents/roles path should be high, got: $got"
got=$(tier "metrics/week notes.md" "agents/roles/révision.md")
[[ "$got" == "high" ]] || fail "a space in another path must not hide the high path, got: $got"
echo "ok: a path with a space and a non-ASCII path"

# A rename is two names. This script does not see git's rename record;
# the caller passes both the old and the new path. If either is high,
# the tier is high.
got=$(tier "docs/watch.sh" "scripts/watcher/watch.sh")
[[ "$got" == "high" ]] || fail "rename from a high path should be high when both names are passed in, got: $got"
got=$(tier "adapters/stub/run.sh" "docs/run.sh")
[[ "$got" == "high" ]] || fail "rename to a high path should be high when both names are passed in, got: $got"
got=$(tier "docs/watch.sh")
[[ "$got" == "low" ]] || fail "the new name alone would be low, got: $got"
echo "ok: a rename whose old or new path is high (both names passed in)"

got=$(tier "metrics/a.md" "README.md")
[[ "$got" == "medium" ]] || fail "low plus a medium path should be medium, got: $got"
echo "ok: the highest tier wins when nothing is high"

got=$(tier "agents/work-orders/a_b-1.md")
[[ "$got" == "medium" ]] || fail "a work order should be medium, not low or high, got: $got"
echo "ok: agents/work-orders is medium"

got=$(tier ".github/ISSUE_TEMPLATE/bug.md")
[[ "$got" == "medium" ]] || fail "an unlisted .github path should be medium, got: $got"
echo "ok: .github outside the protected list is medium, not low"

got=$(tier "containers/station/Containerfile")
[[ "$got" == "high" ]] || fail "containers/ should be high, got: $got"
got=$(tier "adapters/stub/run.sh")
[[ "$got" == "high" ]] || fail "adapters/ should be high, got: $got"
echo "ok: containers and adapters are high"

got=$(tier "scripts/gh-app-token.sh")
[[ "$got" == "high" ]] || fail "a token script should be high, got: $got"
got=$(tier "docs/oauth-notes.md")
[[ "$got" == "high" ]] || fail "an oauth path should be high even under docs/, got: $got"
got=$(tier "metrics/author-notes.md")
[[ "$got" == "low" ]] || fail "author in a metrics name should stay low, got: $got"
echo "ok: secrets and auth paths are high, and author is not auth"

got=$(tier "docs/SECRETS.md")
[[ "$got" == "high" ]] || fail "docs/SECRETS.md should be high, got: $got"
got=$(tier "docs/AUTH.md")
[[ "$got" == "high" ]] || fail "docs/AUTH.md should be high, got: $got"
got=$(tier "metrics/AUTHOR-NOTES.md")
[[ "$got" == "low" ]] || fail "AUTHOR in a metrics name should stay low, got: $got"
echo "ok: uppercase secret and auth names are high, and AUTHOR is not AUTH"

got=$(tier "docs/../scripts/watcher/watch.sh")
[[ "$got" == "high" ]] || fail "a .. segment should be high, got: $got"
got=$(tier "metrics/foo..bar.md")
[[ "$got" == "low" ]] || fail "a double dot inside a file name should stay low, got: $got"
echo "ok: a .. path segment is high"

got=$(tier "package-lock.json")
[[ "$got" == "high" ]] || fail "a protected lockfile should be high, got: $got"
echo "ok: a protected-paths hit is high"

# The classifier never opens the path. A missing file still ranks.
got=$(tier "metrics/does-not-exist-on-purpose.md")
[[ "$got" == "low" ]] || fail "a missing metrics path should still be low, got: $got"
echo "ok: the tier does not depend on opening the path"

echo "ok  risk-tier tests"
