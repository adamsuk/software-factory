#!/usr/bin/env bash
# Offline tests for the provider usage-limit pause and exit 127 handling in
# scripts/watcher/watch.sh (#690). A limit message leaves the issue
# factory:ready with no blocked comment, records the reset time, and pauses
# provider calls until it passes; exit 127 is reported once as a host problem.
# Functions are sourced and swap_factory_label, needs_scott are stubbed.
# shellcheck disable=SC2016  # the snippets expand inside the child bash
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
pass() { echo "ok: $tname"; }

export FACTORY_WATCH_ROOT="$work/root"
export FACTORY_BUDGET_FILE="$work/budget.json"
export FACTORY_LEDGER_FILE="$work/ledger.csv"
export FACTORY_HOME_REPO=acme/software-factory
export FACTORY_REPOS="acme/software-factory"
unset FACTORY_BLOCKED_OWNERS FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE GH_TOKEN LANE
mkdir -p "$FACTORY_WATCH_ROOT/state"
printf '%s\n' '{"max_grok_build_runs_per_week":20,"max_grok_build_runs_per_day":20,"max_runs_per_loop":5}' > "$FACTORY_BUDGET_FILE"

# Run a snippet with watch.sh sourced and the two side effects stubbed.
run() {
  bash -c '
    # shellcheck disable=SC1090
    source "$1"
    swap_factory_label() { echo "LABEL $1 $2 $3" >> "$CALLS"; }
    needs_scott() { echo "NEEDS $1" >> "$CALLS"; }
    eval "$2"' _ "$root/scripts/watcher/watch.sh" "$1"
}
export CALLS="$work/calls"
: > "$CALLS"
state="$FACTORY_WATCH_ROOT/state"

tname="build limit: back to ready, no blocked label or needs-scott, reset recorded"
future=$(date -d '+3 hours' '+%b %-d, %-I%P')
printf '%s\n' "run-work-order: usage limit: You've hit your 5-hour limit · resets ${future} (UTC)" > "$work/wlog"
W="$work/wlog" run 'usage_limit_in "$W" && build_provider_problem acme/software-factory 12 0 build "$W"' > /dev/null 2>&1 \
  || fail "limit not detected"
grep -qx 'LABEL acme/software-factory 12 factory:ready' "$CALLS" || fail "not set back to ready: $(cat "$CALLS")"
! grep -q 'blocked\|NEEDS' "$CALLS" || fail "blocked or needs-scott recorded"
until_ep=$(cat "$state/provider-pause-until")
(( until_ep > $(date +%s) + 3600 )) || fail "reset time not in the future: $until_ep"
pass

tname="reset time parsed from the message"
ep=$(W="$work/wlog" run 'usage_limit_reset_epoch "$W"' 2> /dev/null)
[[ $ep == "$until_ep" ]] || fail "got $ep want $until_ep"
pass

tname="pause: provider calls skipped with one log line per cycle"
out=$(run 'provider_paused && echo PAUSED' 2>&1)
grep -q PAUSED <<< "$out" || fail "not paused: $out"
[[ $(grep -c 'provider paused until' <<< "$out") == 1 ]] || fail "expected one log line: $out"
: > "$CALLS"
ISSUE_CACHE="$work/cache"
printf '%s\n' '{"repo":"acme/software-factory","number":12,"title":"t","body":"","labels":[{"name":"factory:ready"},{"name":"factory:triage"}]}' > "$ISSUE_CACHE"

out=$(run "ISSUE_CACHE=$ISSUE_CACHE; step_build; step_triage; echo done" 2>&1)
[[ $(grep -c 'provider paused until' <<< "$out") == 2 ]] || fail "both lanes should log: $out"
[[ ! -s $CALLS ]] || fail "labels touched while paused"
pass

tname="resume once the reset time has passed"
echo $(( $(date +%s) - 5 )) > "$state/provider-pause-until"
out=$(run 'provider_paused || echo RESUMED' 2>&1)
grep -q RESUMED <<< "$out" || fail "still paused: $out"
[[ ! -e $state/provider-pause-until ]] || fail "pause file left behind"
pass

tname="unparsable reset falls back to about an hour"
printf '%s\n' "You've hit your limit" > "$work/w2"
ep=$(W="$work/w2" run 'usage_limit_reset_epoch "$W"' 2> /dev/null)
(( ep > $(date +%s) + 3000 && ep <= $(date +%s) + 3700 )) || fail "fallback $ep"
pass

tname="exit 127: one host-problem report, issue back to ready, no pause"
: > "$CALLS"
run 'build_provider_problem acme/software-factory 12 1 build x; build_provider_problem acme/software-factory 13 1 build x' > /dev/null 2>&1
[[ $(grep -c '^NEEDS host-provider-missing$' "$CALLS") == 2 ]] || fail "stub should see key each call: $(cat "$CALLS")"
grep -qx 'LABEL acme/software-factory 12 factory:ready' "$CALLS" || fail "not ready"
! grep -q 'factory:blocked' "$CALLS" || fail "blocked"
[[ ! -e $state/provider-pause-until ]] || fail "127 must not pause"
pass

tname="needs_scott dedups the host-problem key"
: > "$CALLS"
rm -f "$state/host-provider-missing"
mkdir -p "$work/n"
out=$(bash -c '
  source "$1"
  notify_event() { :; }
  needs_scott host-provider-missing m1; needs_scott host-provider-missing m2
  grep -c "" "$NEEDS"' _ "$root/scripts/watcher/watch.sh" 2>&1) || true
grep -q 'already recorded: host-provider-missing' <<< "$out" || fail "second report not deduped: $out"
pass

tname="run-work-order echoes the limit message"
grep -q 'usage limit: ' "$root/scripts/run-work-order.sh" || fail "missing"
pass
