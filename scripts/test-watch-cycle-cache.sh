#!/usr/bin/env bash
# The watcher reads each PR's gate once per cycle (#629). Offline: sources
# watch.sh (main is guarded), puts a fake gh that counts calls first on PATH,
# and stubs scripts/pr-status.sh and the ready gate. Shows (a) one gate read
# for a PR no step acts on, (b) a PR the cycle comments on or dismisses a
# review on is gated afresh, (c) a PR with a needs-scott marker for its current
# head and base makes no gh calls in the two conflict steps, and a new head
# makes it eligible again, (d) pr-status.sh runs at most once per repo per
# cycle and its output reaches ready-gate.sh through --status-file.
# shellcheck disable=SC2034,SC2153
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
exec 3>&2
fail() {
  printf 'FAIL: %s\n' "$*" >&3
  [[ ! -f ${work}/stderr.log ]] || tail -n 15 "${work}/stderr.log" >&3
  exit 1
}
pass() { printf 'ok: %s\n' "$*"; }
check() { # name want got
  [[ $3 == "$2" ]] || fail "$1: want $2, got $3"
  pass "$1"
}

H1=1111111111111111111111111111111111111111
H2=2222222222222222222222222222222222222222
B1=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
export FAKE_DIR=$work/fake
mkdir -p "$FAKE_DIR/bin"
: > "$FAKE_DIR/calls"
printf '%s' "$H1" > "$FAKE_DIR/head"
printf '%s' "$B1" > "$FAKE_DIR/base"

# Fake gh: counts every call in $FAKE_DIR/calls and serves one DIRTY PR whose
# only file is a workflow (so it is sensitive).
cat > "$FAKE_DIR/bin/gh" << 'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_DIR:?}/calls"
head=$(cat "$FAKE_DIR/head"); base=$(cat "$FAKE_DIR/base")
case "$1 $2" in
  "pr list") printf '[{"number":7,"headRefOid":"%s","baseRefOid":"%s"},{"number":8,"headRefOid":"%s","baseRefOid":"%s"}]\n' "$head" "$base" "$head" "$base" ;;
  "pr view") printf '{"headRefOid":"%s","baseRefOid":"%s","mergeStateStatus":"DIRTY","statusCheckRollup":[],"body":"","title":"t","headRefName":"factory/7-x","url":"u","commits":[],"state":"OPEN"}\n' "$head" "$base" ;;
  "pr comment") ;;
  "api --paginate")
    case "$3" in
      */files) printf 'added\t.github/workflows/ci.yml\t\n' ;;
      *) ;;
    esac
    ;;
  "api --method") ;;
  *) echo "unmocked gh: $*" >&2; exit 99 ;;
esac
FAKE
chmod +x "$FAKE_DIR/bin/gh"

# Stubs for the two scripts run_ready_gate calls.
cat > "$FAKE_DIR/pr-status.sh" << 'STUB'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "${FAKE_DIR:?}/status-runs"
[[ ! -f $FAKE_DIR/status.fail ]] || exit 1
printf '%s#7 author=x head=1111111 checks=green reviews=- threads=0 verdict=ready tier=low\n' "$1"
STUB
cat > "$FAKE_DIR/ready-gate.sh" << 'STUB'
#!/usr/bin/env bash
sf=none
while [[ $# -gt 0 ]]; do
  [[ $1 != --status-file ]] || sf=$2
  shift
done
printf '%s\n' "$sf" >> "${FAKE_DIR:?}/gate-runs"
STUB
chmod +x "$FAKE_DIR/pr-status.sh" "$FAKE_DIR/ready-gate.sh"

export HOME=$work/home
mkdir -p "$HOME"
export FACTORY_WATCH_ROOT=$work/root FACTORY_HOME_REPO=acme/factory FACTORY_REPOS="acme/factory acme/other"
export PATH=$FAKE_DIR/bin:$PATH
unset FACTORY_FOCUS FACTORY_BLOCKED_OWNERS || true
# shellcheck disable=SC1091
source "$here/watcher/watch.sh"
# shellcheck disable=SC2153
mkdir -p "$STATE" "$WORK" "$ORDERS"
touch "$LOG"
exec 2>> "$work/stderr.log"

# Count real gate reads by wrapping merge_gate_read.
eval "orig_$(declare -f merge_gate_read)"
GATE_READS=0
merge_gate_read() { GATE_READS=$((GATE_READS + 1)); orig_merge_gate_read "$@"; }

calls() { wc -l < "$FAKE_DIR/calls" | tr -d ' '; }
new_cycle() {
  CYCLE_DIR=$(mktemp -d "$work/cycle.XXXXXX")
  gate_cache_reset
  GATE_READS=0
  : > "$FAKE_DIR/calls"
  : > "$FAKE_DIR/status-runs"
  : > "$FAKE_DIR/gate-runs"
}
runs() { wc -l < "$1" | tr -d ' '; }

# (a) One gate read for a PR no step acts on: the steps' repeat calls are
# served from the cycle cache, with no gh call and the same values.
new_cycle
collect_pr_ids
merge_gate acme/factory 7 || true
first_calls=$(calls)
first_sha=$GATE_SHA first_merge=$GATE_MERGE first_reason=$GATE_REASON
for _ in 1 2 3 4 5 6 7 8 9 10; do merge_gate acme/factory 7 || true; done
check "(a) ten more steps add no gate read" 1 "$GATE_READS"
check "(a) ten more steps add no gh call" "$first_calls" "$(calls)"
check "(a) cached gate keeps GATE_SHA" "$first_sha" "$GATE_SHA"
check "(a) cached gate keeps GATE_MERGE" "$first_merge" "$GATE_MERGE"
check "(a) cached gate keeps GATE_REASON" "$first_reason" "$GATE_REASON"
pr_is_sensitive acme/factory 7 || fail "(a) workflow PR should be sensitive"
files_calls=$(calls)
pr_is_sensitive acme/factory 7 || fail "(a) workflow PR should be sensitive"
check "(a) sensitivity answer cached by head and base" "$files_calls" "$(calls)"
check "(a) PR_SENS_WHY survives the cache" "yes" "$([[ $PR_SENS_WHY == "protected paths" ]] && echo yes || echo "[$PR_SENS_WHY]")"
merge_gate acme/factory 8 || true
check "(a) another PR is its own read" 2 "$GATE_READS"
# A new cycle never reuses the entry.
new_cycle
merge_gate acme/factory 7 || true
check "(a) a new cycle reads again" 1 "$GATE_READS"

# (b) A PR the cycle comments on, or dismisses a review on, is gated afresh.
new_cycle
merge_gate acme/factory 7 || true
merge_gate acme/factory 8 || true
comment_pr acme/factory 7 '@coderabbitai review' "" || fail "(b) comment failed"
merge_gate acme/factory 7 || true
check "(b) a commented PR is gated again" 3 "$GATE_READS"
merge_gate acme/factory 8 || true
check "(b) an untouched PR stays cached" 3 "$GATE_READS"
dismiss_one_review acme/factory 8 123 || fail "(b) dismiss failed"
merge_gate acme/factory 8 || true
check "(b) a PR with a dismissed review is gated again" 4 "$GATE_READS"
merge_gate acme/factory 8 || true
check "(b) and cached again after that" 4 "$GATE_READS"
# A merge, like a push, drops the entry through the same helper.
gate_cache_drop acme/factory 7
merge_gate acme/factory 7 || true
check "(b) gate_cache_drop forces a fresh gate" 5 "$GATE_READS"

# A verdict saved after the gate was cached (ir_save_result) is seen too.
new_cycle
merge_gate acme/factory 7 || true
printf '{"verdict":"FIX","summary":"x"}\n' > "$(ir_result_file acme/factory 7 "$H1")"
merge_gate acme/factory 7 || true
check "(b) a verdict saved this cycle is gated afresh" 2 "$GATE_READS"
check "(b) and the gate sees it" FIX "$GATE_IR"
rm -f "$(ir_result_file acme/factory 7 "$H1")"

# (c) A needs-scott marker for the current head and base: no gh call at all.
new_cycle
collect_pr_ids
slug=$(repo_slug acme/factory)
for n in 7 8; do : > "$STATE/crconflict-sens-${slug}-${n}-${H1}-${B1}"; done
PR_IDS=("acme/factory|7" "acme/factory|8")
: > "$FAKE_DIR/calls"
step_cr_conflict_comment
step_conflict_fallback
check "(c) marker for head and base: no gh calls in either step" 0 "$(calls)"
grep -q "crconflict skip acme/factory#7: needs-scott crconflict-sens already recorded for 1111111" "$LOG" \
  || fail "(c) skip line missing from the log"
check "(c) one short line per PR per step" 4 "$(grep -c 'needs-scott crconflict-sens already recorded' "$LOG")"
# A new head makes it eligible again.
printf '%s' "$H2" > "$FAKE_DIR/head"
new_cycle
collect_pr_ids
PR_IDS=("acme/factory|7")
: > "$FAKE_DIR/calls"
step_cr_conflict_comment
[[ $(calls) -gt 0 ]] || fail "(c) a new head must be read again"
pass "(c) a new head makes the PR eligible again (step_cr_conflict_comment)"
: > "$FAKE_DIR/calls"
step_conflict_fallback
[[ -e $STATE/crconflict-sens-${slug}-7-${H2}-${B1} ]] || fail "(c) the new head should get its own needs-scott marker"
pass "(c) a new head makes the PR eligible again (step_conflict_fallback)"
# A new base alone does the same.
printf '%s' "$H1" > "$FAKE_DIR/head"
printf '%s' "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb" > "$FAKE_DIR/base"
new_cycle
collect_pr_ids
PR_IDS=("acme/factory|7")
: > "$FAKE_DIR/calls"
step_cr_conflict_comment
[[ $(calls) -gt 0 ]] || fail "(c) a new base must be read again"
pass "(c) a new base makes the PR eligible again"

# (d) pr-status.sh at most once per repo per cycle, passed in by --status-file.
export PR_STATUS_CMD=$FAKE_DIR/pr-status.sh READY_GATE_CMD=$FAKE_DIR/ready-gate.sh
new_cycle
for n in 7 8 9; do run_ready_gate acme/factory "$n" "$H1" > /dev/null; done
run_ready_gate acme/other 7 "$H1" > /dev/null
run_ready_gate acme/other 8 "$H1" > /dev/null
check "(d) pr-status.sh ran once per repo" 2 "$(runs "$FAKE_DIR/status-runs")"
check "(d) ready gate ran per PR" 5 "$(runs "$FAKE_DIR/gate-runs")"
[[ $(sort -u "$FAKE_DIR/gate-runs" | grep -c '^none$') -eq 0 ]] || fail "(d) a gate run got no --status-file"
check "(d) the status file is shared inside a repo" 2 "$(sort -u "$FAKE_DIR/gate-runs" | wc -l | tr -d ' ')"
grep -q 'acme/factory#7 ' "$(head -n 1 "$FAKE_DIR/gate-runs")" || fail "(d) status file lacks the pr-status output"
pass "(d) --status-file holds the pr-status.sh output"
new_cycle
run_ready_gate acme/factory 7 "$H1" > /dev/null
check "(d) a new cycle reads pr-status.sh again" 1 "$(runs "$FAKE_DIR/status-runs")"
# A failed read is not retried this cycle and the gate reads live.
new_cycle
: > "$FAKE_DIR/status.fail"
run_ready_gate acme/factory 7 "$H1" > /dev/null
run_ready_gate acme/factory 8 "$H1" > /dev/null
check "(d) a failed status read is not repeated" 1 "$(runs "$FAKE_DIR/status-runs")"
check "(d) a failed status read falls back to a live gate" 2 "$(grep -c '^none$' "$FAKE_DIR/gate-runs")"

echo "all watch-cycle-cache tests passed"
