#!/usr/bin/env bash
# The watcher wraps a plain-text adapter reply so its jq parsers find the
# verdict (#589). Offline: extracts functions from watch.sh.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }
src=$root/scripts/watcher/watch.sh
for fn in wrap_plain_reply ir_save_result parse_dependabot_output; do
  awk -v f="$fn" '$0 ~ "^"f"\\(\\)" {p=1} p {print} p && /^\}/ {exit}' "$src" > "$work/$fn.sh"
  [[ -s $work/$fn.sh ]] || fail "$fn not found in watch.sh"
done
cat "$work"/*.sh > "$work/all.sh"
# shellcheck disable=SC1091
source "$work/all.sh"
sha=abc1234deadbeef000000000000000000000000

printf '%s\n' 'Review done.' '```json' '{"verdict":"PASS","summary":"Meets the criteria.","fix":[]}' '```' 'VERDICT: PASS' > "$work/a.out"
wrap_plain_reply "$work/a.out"
ir_save_result "$work/a.out" "$work/a.json" "$sha"
[[ $(jq -r .verdict "$work/a.json") == PASS ]] || fail "fenced json: verdict"
[[ $(jq -r .summary "$work/a.json") == "Meets the criteria." ]] || fail "fenced json: summary"
pass "fenced JSON verdict in plain text is saved"

printf '%s\n' 'Looks fine.' 'VERDICT: PASS' > "$work/b.out"
wrap_plain_reply "$work/b.out"
ir_save_result "$work/b.out" "$work/b.json" "$sha"
[[ $(jq -r .verdict "$work/b.json") == PASS ]] || fail "line only: verdict"
[[ $(jq -r .summary "$work/b.json") == *"Verdict line only"* ]] || fail "line only: summary"
pass "verdict-line fallback works on plain text"

printf '%s\n' 'Bump is routine.' 'VERDICT: SAFE' > "$work/c.out"
wrap_plain_reply "$work/c.out"
[[ $(parse_dependabot_output "$work/c.out" | head -1) == "VERDICT: SAFE" ]] || fail "dependabot SAFE"
pass "dependabot triage reads SAFE from plain text"

env='{"structuredOutput":null,"text":"x","total_cost_usd":0.5}'
printf '%s' "$env" > "$work/d.out"
wrap_plain_reply "$work/d.out"
[[ $(cat "$work/d.out") == "$env" ]] || fail "grok envelope changed"
pass "JSON envelope is left unchanged"

# shellcheck disable=SC2016 # literal source text, not an expansion
grep -F -q '[[ $provider == grok ]] || wrap_plain_reply "$out"' "$src" || fail "run_grok does not call wrap_plain_reply"
pass "run_grok wraps adapter output only"
pass "all plain reply tests passed"
