#!/usr/bin/env bash
# Offline tests for the independent-review retry: a failed run posts nothing,
# is counted per head, stops after 3 attempts with one maintainer notice, and a
# real ESCALATE is saved as before. Extracts functions from watch.sh; no gh.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

src="$root/scripts/watcher/watch.sh"
extract() {
  awk -v n="$1" '$0 ~ "^"n"\\(\\)" {p=1} p {print} p && /^\}/ {exit}' "$src"
}
{
  echo 'IR_MAX_ATTEMPTS=3'
  for f in ir_fail_file ir_attempts_exhausted ir_record_failure ir_save_result; do
    extract "$f"
  done
} > "$work/fns.sh"
grep -q 'ir_record_failure()' "$work/fns.sh" || fail "extract missed ir_record_failure"

STATE="$work/state"; mkdir -p "$STATE"
repo_slug() { printf '%s' "${1//\//_}"; }
log() { :; }
notify_event() { printf '%s|%s\n' "$1" "$2" >> "$work/events"; }
# shellcheck disable=SC1091
source "$work/fns.sh"

repo=acme/x; pr=7; sha=abc1234deadbeef000000000000000000000000
result="$work/result.json"

# Unusable output: failed run, no result file (so no comment is posted).
printf '%s\n' '{"text":"You have hit your usage limit."}' > "$work/limit.grok"
rc=0; ir_save_result "$work/limit.grok" "$result" "$sha" strict || rc=$?
(( rc != 0 )) || fail "unusable output should fail"
[[ ! -e $result ]] || fail "result written for a failed run"
pass "unusable output writes no result"

# Attempts 1 and 2 are retried; no notice yet.
ir_attempts_exhausted "$repo" "$pr" "$sha" && fail "exhausted before any failure"
ir_record_failure "$repo" "$pr" "$sha"
ir_attempts_exhausted "$repo" "$pr" "$sha" && fail "exhausted after 1"
ir_record_failure "$repo" "$pr" "$sha"
ir_attempts_exhausted "$repo" "$pr" "$sha" && fail "exhausted after 2"
[[ ! -e $work/events ]] || fail "notified before the third failure"
pass "failures 1 and 2 are retried without a notice"

# Third failure: notify once; a fourth attempt is blocked and does not renotify.
ir_record_failure "$repo" "$pr" "$sha"
ir_attempts_exhausted "$repo" "$pr" "$sha" || fail "not exhausted after 3"
ir_record_failure "$repo" "$pr" "$sha"
[[ $(wc -l < "$work/events") -eq 1 ]] || fail "expected exactly one notice"
grep -q '^needs-scott|' "$work/events" || fail "wrong event type"
pass "third failure notifies once; fourth attempt does not run"

# A new head starts fresh.
ir_attempts_exhausted "$repo" "$pr" "fff1234deadbeef000000000000000000000000" && fail "new head blocked"
pass "a new head gets its own attempts"

# Real ESCALATE verdict is saved unchanged.
printf '%s\n' '{"structuredOutput":{"verdict":"ESCALATE","summary":"Tests weakened.","fix":[],"dismissed":[],"escalate":["Test deleted"]}}' > "$work/esc.grok"
ir_save_result "$work/esc.grok" "$result" "$sha"
[[ $(jq -r .verdict "$result") == ESCALATE ]] || fail "real ESCALATE not saved"
jq -e '.escalate == ["Test deleted"]' "$result" >/dev/null || fail "escalate reasons changed"
pass "real ESCALATE still saved"

# Wiring: the review loop uses the failure path and the attempt cap.
grep -q 'if ! ir_save_result' "$src" || fail "loop does not check ir_save_result"
# shellcheck disable=SC2016
grep -q 'ir_record_failure "\$repo" "\$pr" "\$GATE_SHA"' "$src" || fail "loop does not record failures"
grep -q 'if ir_attempts_exhausted' "$src" || fail "loop does not check the cap"
pass "review loop is wired to the retry path"
