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

# --- FIX round trip on claudecode (#703) ------------------------------------
# step_fix_fallback runs with FACTORY_PROVIDER=claudecode for an ordinary PR
# and a sensitive PR: the fix run starts (run_grok kind fix, which routes to
# the provider adapter), the fix is pushed, a round is counted, and the new
# head has no verdict yet, so step_independent_review reviews it again. The
# cap and scoped_fix_enforce are exercised, not changed.
{
  for f in read_rounds sha_ok ir_result_file safe_branch step_fix_fallback; do
    extract "$f"
  done
} > "$work/fix-fns.sh"
grep -q 'step_fix_fallback()' "$work/fix-fns.sh" || fail "extract missed step_fix_fallback"

# shellcheck disable=SC2034,SC2329,SC2016
fix_case() { # $1 tag, $2 sensitive (0|1), $3 starting rounds
  local tag=$1 is_sens=$2 rounds=$3
  (
    export FACTORY_PROVIDER=claudecode
    w="$work/fix-$tag"; mkdir -p "$w/state" "$w/cycle" "$w/origin"
    git init -q --bare "$w/remote.git"
    git init -q -b factory/703-x "$w/clone"
    git -C "$w/clone" config user.name t; git -C "$w/clone" config user.email t@e.com
    echo one > "$w/clone/a.txt"; git -C "$w/clone" add -A; git -C "$w/clone" commit -q -m init
    git -C "$w/clone" remote add origin "$w/remote.git"; git -C "$w/clone" push -q origin factory/703-x
    git -C "$w/clone" fetch -q origin
    STATE="$w/state"; CYCLE_DIR="$w/cycle"; DRY=0; DID_MUTATE=0
    PR_IDS=("acme/x|7"); : > "$w/calls"
    printf '%s\n' "$rounds" > "$STATE/rounds-acme_x-7"
    repo_slug() { printf '%s' "${1//\//_}"; }
    log() { :; }
    note() { :; }
    needs_scott() { echo "needs_scott $1" >> "$w/calls"; }
    merge_gate() {
      GATE_IR=FIX; GATE_VERDICT=ok; GATE_MERGE=CLEAN; GATE_PROTECTED=n
      GATE_SHA=$(git -C "$w/clone" rev-parse HEAD); GATE_SHORT=${GATE_SHA:0:7}
      GATE_BRANCH=factory/703-x; GATE_TITLE=t; GATE_BODY=b; PR_SENS_WHY=protected
      return 0
    }
    pr_in_focus() { return 0; }
    pr_is_lockfile_only() { return 1; }
    pr_is_sensitive() { (( is_sens )); }
    pr_needs_coderabbit() { return 1; }
    ir_list_text() { echo "- Review: fix a.txt"; }
    fetch_unresolved_threads() { :; }
    grok_job_available() { return 0; }
    ensure_work_clone() { printf '%s' "$w/clone"; }
    coderabbit_commit_shas() { :; }
    pr_original_files() { echo a.txt; }
    scoped_fix_enforce() { echo "enforce" >> "$w/calls"; return 0; }
    worktree_protected_paths() { :; }
    write_untrusted_block() { :; }
    comment_pr() { echo "comment $2 $3" >> "$w/calls"; }
    state_age_secs() { echo 0; }
    record_red_check() { return 0; }
    run_grok() { echo "run_grok $1 provider=$FACTORY_PROVIDER" >> "$w/calls"; echo two > "$5/a.txt"; }
    # shellcheck disable=SC1091
    source "$work/fix-fns.sh"
    old=$(git -C "$w/clone" rev-parse HEAD)
    step_fix_fallback
    echo "$old" > "$w/old"
    git -C "$w/clone" rev-parse HEAD > "$w/new"
    cat "$STATE/rounds-acme_x-7" > "$w/rounds_after"
  )
}

fix_case ordinary 0 0
w="$work/fix-ordinary"
grep -q 'run_grok fix provider=claudecode' "$w/calls" || fail "claudecode FIX on an ordinary PR did not start the fix run"
! grep -q '^enforce' "$w/calls" || fail "ordinary PR used the sensitive scope check"
[[ $(cat "$w/rounds_after") == 1 ]] || fail "ordinary fix did not count a round"
[[ $(cat "$w/old") != "$(cat "$w/new")" ]] || fail "ordinary fix made no new head"
git -C "$w/remote.git" rev-parse factory/703-x | grep -q "$(cat "$w/new")" || fail "ordinary fix not pushed"
grep -q 'comment 7 @coderabbitai full review' "$w/calls" || fail "no re-review request after the fix"
[[ ! -e $(ir_result_file acme/x 7 "$(cat "$w/new")" 2>/dev/null || echo /nonexistent) ]] || fail "new head already has a verdict"
pass "claudecode FIX on an ordinary PR runs the fix and leaves the new head for review"

fix_case sensitive 1 1
w="$work/fix-sensitive"
grep -q 'run_grok fix provider=claudecode' "$w/calls" || fail "claudecode FIX on a sensitive PR did not start the fix run"
grep -q '^enforce' "$w/calls" || fail "sensitive PR skipped scoped_fix_enforce"
[[ $(cat "$w/rounds_after") == 2 ]] || fail "sensitive fix did not count a round"
[[ $(cat "$w/old") != "$(cat "$w/new")" ]] || fail "sensitive fix made no new head"
pass "claudecode FIX on a sensitive PR runs the scoped fix and counts the round"

fix_case capped 0 3
w="$work/fix-capped"
! grep -q 'run_grok' "$w/calls" || fail "fix ran past the 3-round cap"
pass "the 3-round cap still stops the fix run"

# Wiring: the new head's review and the fix path are provider-neutral.
# shellcheck disable=SC2016
grep -q 'fix) provider=${FACTORY_PROVIDER:-grok}' "$src" || fail "fix call site is not provider-routed"
# shellcheck disable=SC2016
grep -q 'review|dependabot-triage) provider=${FACTORY_PROVIDER:-grok}' "$src" || fail "review call site is not provider-routed"
pass "fix and review call sites both follow FACTORY_PROVIDER"
