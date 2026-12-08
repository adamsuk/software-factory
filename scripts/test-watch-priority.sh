#!/usr/bin/env bash
# The watcher orders its issue queues by one ranking: priority: next, P0..P3,
# unprioritised, then oldest createdAt, repo, number (#598). Labels only
# reorder; they never make an issue eligible. Offline: extracts the ranking and
# issue_rows_with_label from watch.sh and reads a fake ISSUE_CACHE.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$here/watcher/watch.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

# PRIORITY_JQ_DEF='...' (multi-line, ends at the closing quote line).
awk '/^PRIORITY_JQ_DEF=/ {p=1} p {print} p && /\x27$/ {exit}' "$src" > "$work/def.sh"
awk '/^issue_rows_with_label\(\)/ {p=1} p {print} p && /^\}/ {exit}' "$src" > "$work/fn.sh"
[[ -s $work/def.sh && -s $work/fn.sh ]] || fail "ranking or issue_rows_with_label not found in watch.sh"
# shellcheck disable=SC1091
source "$work/def.sh"
# shellcheck disable=SC1091
source "$work/fn.sh"
# The triage queue's jq line, run against the same cache.
triage_line=$(grep -F 'select(any(.labels[]?; .name == "factory:triage"))' "$src" | grep 'sort_by(' | head -1)
[[ -n $triage_line ]] || fail "triage queue line not found"
grep -q 'sort_by(pkey)' <<< "$triage_line" || fail "step_triage does not use the shared ranking"

ISSUE_CACHE=$work/issues.jsonl
row() { # number created repo labels...
  local n=$1 c=$2 r=$3; shift 3
  local l; l=$(printf '%s\n' "$@" | jq -R '{name: .}' | jq -s -c .)
  jq -n -c --argjson n "$n" --arg c "$c" --arg r "$r" --argjson l "$l" \
    '{number:$n, createdAt:$c, repo:$r, title:"t", labels:$l}'
}
nums() { jq -r '.number' | paste -sd' ' -; }
triage() {
  local jqprog
  # shellcheck disable=SC2016
  jqprog=$(sed -E 's/^.*jq -s -c "\$PRIORITY_JQ_DEF"\x27//; s/\x27 "\$ISSUE_CACHE"\).*$//' <<< "$triage_line")
  jq -s -c "$PRIORITY_JQ_DEF$jqprog" "$ISSUE_CACHE"
}

# Triage: newer flagged beats older unflagged; P0 > P1 > none whatever the age.
{
  row 1 2026-01-01T00:00:00Z a/r factory:triage
  row 2 2026-06-01T00:00:00Z a/r factory:triage "priority: next"
  row 3 2026-02-01T00:00:00Z a/r factory:triage "priority: P1"
  row 4 2026-09-01T00:00:00Z a/r factory:triage "priority: P0"
  row 5 2026-03-01T00:00:00Z a/r factory:ready
} > "$ISSUE_CACHE"
got=$(triage | nums)
[[ $got == "2 4 3 1" ]] || fail "triage order: got '$got', want '2 4 3 1'"
pass "triage: next, then P0, P1, unprioritised, whatever the age"

# Build pickup: same order; priority: next without factory:ready is never output.
{
  row 10 2026-01-01T00:00:00Z a/r factory:ready
  row 11 2026-06-01T00:00:00Z a/r factory:ready "priority: next"
  row 12 2026-02-01T00:00:00Z a/r factory:ready "priority: P2"
  row 13 2026-09-01T00:00:00Z a/r factory:ready "priority: P0"
  row 14 2026-01-01T00:00:00Z a/r factory:blocked "priority: next"
  row 15 2026-01-01T00:00:00Z a/r factory:triage "priority: next"
  row 16 2026-01-01T00:00:00Z a/r "priority: next"
  row 17 2026-01-01T00:00:00Z a/r factory:ready
} > "$ISSUE_CACHE"
got=$(issue_rows_with_label factory:ready | nums)
[[ $got == "11 13 12 10 17" ]] || fail "ready order: got '$got', want '11 13 12 10 17'"
pass "factory:ready pickup follows the same order; unlabelled priority: next is never output"

# Ties: createdAt, then repo, then number.
{
  row 30 2026-01-01T00:00:00Z b/r factory:ready
  row 21 2026-01-01T00:00:00Z a/r factory:ready
  row 20 2026-01-01T00:00:00Z a/r factory:ready
  row 31 2025-12-01T00:00:00Z z/r factory:ready
} > "$ISSUE_CACHE"
got=$(issue_rows_with_label factory:ready | nums)
[[ $got == "31 20 21 30" ]] || fail "tie order: got '$got'"
pass "ties break on createdAt, repo, number"

# factory-flagged.sh gives the same order for the same input.
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'FAKE'
#!/usr/bin/env bash
cat "$MOCK_ISSUES"
FAKE
chmod +x "$work/bin/gh"
{
  row 1 2026-01-01T00:00:00Z a/r "priority: next"
  row 2 2026-06-01T00:00:00Z a/r "priority: next" "priority: P0"
  row 3 2026-02-01T00:00:00Z a/r "priority: next" "priority: P1"
  row 4 2026-03-01T00:00:00Z a/r "priority: next" "priority: P1"
  row 5 2026-01-01T00:00:00Z a/r "priority: next" "priority: P3"
} > "$ISSUE_CACHE"
jq -s -c . "$ISSUE_CACHE" > "$work/issues.json"
want=$(jq -s -c "$PRIORITY_JQ_DEF"'sort_by(pkey) | .[]' "$ISSUE_CACHE" | nums)
got=$(PATH="$work/bin:$PATH" MOCK_ISSUES="$work/issues.json" "$here/factory-flagged.sh" --repo a/r \
  | grep -oE '#[0-9]+' | tr -d '#' | paste -sd' ' -)
[[ $got == "$want" ]] || fail "factory-flagged order '$got' differs from watcher '$want'"
pass "factory-flagged.sh and the watcher agree on the order"

echo "all watch priority tests passed"
