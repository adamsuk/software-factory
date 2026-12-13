#!/usr/bin/env bash
# Offline tests for the red-check record in scripts/watcher/watch.sh (#227).
# Before the CI fix path the watcher runs scripts/gate-issue.sh, which writes
# <work-order>.red-record ("<name> <new|seen-before> maintainer"). A new red check
# still gets a fix; a seen-before one does not start another fix.
# A fake gh is first on PATH and serves canned JSON. Nothing contacts GitHub.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
script="$root/scripts/watcher/watch.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
pass() { echo "ok: $tname"; }

export FACTORY_WATCH_ROOT="$work/root"
export FACTORY_BUDGET_FILE="$work/budget.json"
export FACTORY_LEDGER_FILE="$work/ledger.csv"
export FACTORY_HOME_REPO=acme/software-factory
export FACTORY_REPOS="acme/software-factory"
unset FACTORY_BLOCKED_OWNERS FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE GH_TOKEN
export GH_LOG="$work/gh.log"
mkdir -p "$work/bin" "$FACTORY_WATCH_ROOT/state"
printf '%s\n' '{"max_grok_build_runs_per_week":20,"max_grok_build_runs_per_day":20,"max_runs_per_loop":5,"max_coderabbit_requests_per_hour":8}' > "$FACTORY_BUDGET_FILE"
: > "$GH_LOG"

# FAKE_COMMENTS is the issue comments JSON. The one required check, "tests",
# is red. The token-looking string must never reach the log or the record.
cat > "$work/bin/gh" << 'ENDGH'
#!/bin/bash
printf '%s\n' "$*" >> "${GH_LOG:?}"
case "$*" in
  "issue view"*"--json labels"*) echo '{"labels":[{"name":"factory:gate"}]}' ;;
  "issue view"*"--json comments"*) printf '%s\n' "${FAKE_COMMENTS:-{\"comments\":[]\}}" ;;
  "pr view"*) echo '{"number":9,"baseRefName":"main"}' ;;
  "api"*) printf 'required_checks:\n  - tests\n' ;;
  "pr checks"*) echo '[{"name":"tests","bucket":"fail"}]'; exit 8 ;;
esac
exit 0
ENDGH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

# $0 must not be the watcher's path, or sourcing it runs its main loop.
run_record() { # attempt -> prints "rc"
  FACTORY_FAKE_SECRET="ghp_SECRETSECRETSECRET" bash -c '
    # shellcheck disable=SC1090
    source "$1"
    rc=0
    record_red_check acme/software-factory factory/227-watcher-red-record "$2" acme-software-factory 9 || rc=$?
    echo "$rc"' red-check "$script" "$1" 2> /dev/null | tail -n 1
}
rec="$FACTORY_WATCH_ROOT/state/redorder-acme-software-factory-9.md.red-record"

for lane in main build; do
  export LANE=$lane

  tname="$lane: new red check is recorded and the fix goes on"
  unset FAKE_COMMENTS
  rm -f "$rec" "$FACTORY_WATCH_ROOT/state/gate-issue.err"
  [[ $(run_record 1) == 0 ]] || fail "new failure should enter the fix path"
  [[ $(cat "$rec") == "tests new maintainer" ]] || fail "record: $(cat "$rec" 2>&1) $(cat "$FACTORY_WATCH_ROOT/state/gate-issue.err" 2>&1) $(cat "$GH_LOG")"
  grep -q 'issue comment 227' "$GH_LOG" || fail "gate-issue did not comment"
  pass

  tname="$lane: seen-before red check starts no second fix"
  export FAKE_COMMENTS='{"comments":[{"createdAt":"2026-12-10T00:00:00Z","body":"<!-- factory:gate -->\nred: tests"}]}'
  rm -f "$rec" "$FACTORY_WATCH_ROOT/state/gate-issue.err"
  [[ $(run_record 2) == 1 ]] || fail "seen-before failure should not get another fix"
  [[ $(cat "$rec") == "tests seen-before maintainer" ]] || fail "record: $(cat "$rec" 2>&1) $(cat "$FACTORY_WATCH_ROOT/state/gate-issue.err" 2>&1) $(cat "$GH_LOG")"
  pass
  unset FAKE_COMMENTS

  tname="$lane: a branch that is not factory/<N>-* skips the record"
  rc=0
  FACTORY_FAKE_SECRET=x bash -c 'source "$1"; record_red_check acme/software-factory feature/x 1 s 9' red-check "$script" > /dev/null 2>&1 || rc=$?
  [[ $rc == 0 ]] || fail "rc=$rc"
  pass
done

tname="no secret in the record or the gh log"
if grep -rq 'ghp_SECRET' "$rec" "$GH_LOG" "$FACTORY_WATCH_ROOT/state"; then fail "secret leaked"; fi
pass
