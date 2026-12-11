#!/usr/bin/env bash
# Offline tests for requeueing orphaned factory:building issues (#662).
# A fake gh is first on PATH. This suite does not use the network.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

export FACTORY_WATCH_ROOT="$work/root"
export FACTORY_BUDGET_FILE="$work/budget.json"
export FACTORY_LEDGER_FILE="$work/ledger.csv"
export FACTORY_HOME_REPO=acme/software-factory
export FACTORY_REPOS="acme/software-factory"
export FACTORY_APPROVER_LOGIN=acme
unset FACTORY_BLOCKED_OWNERS
export GH_ROOT="$work/gh"
export GH_LOG="$work/gh.log"
LOG="${FACTORY_WATCH_ROOT}/watch.log"
STATE="${FACTORY_WATCH_ROOT}/state"

mkdir -p "$work/bin" "$GH_ROOT"
cat > "$work/bin/gh" << 'ENDGH'
#!/bin/bash
set -u
printf '%s\n' "$*" >> "${GH_LOG:?}"
cmd=${1:-}; shift || true
sub=${1:-}; shift || true
case "$cmd $sub" in
  "issue list")
    # --jq '.[].number' is applied by gh; emulate it.
    jq -r '.[].number' "$GH_ROOT/building.json"
    ;;
  "pr list") cat "$GH_ROOT/prs.json" ;;
  "issue view") echo "factory:building" ;;
  "issue edit"|"issue comment") exit 0 ;;
  *) echo "fake gh: unhandled $cmd $sub" >&2; exit 99 ;;
esac
ENDGH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

t_setup() { # $1 = prs json
  mkdir -p "$GH_ROOT" "$STATE"
  printf '%s\n' '[{"number":113}]' > "$GH_ROOT/building.json"
  printf '%s\n' "$1" > "$GH_ROOT/prs.json"
  : > "$GH_LOG"; : > "$LOG"
  jq -n '{max_grok_build_runs_per_week:20,max_grok_build_runs_per_day:20,max_runs_per_loop:5,max_coderabbit_requests_per_hour:8,focus_issues:[],merge_protected_issues:[]}' > "$FACTORY_BUDGET_FILE"
}
t_requeued() {
  grep -F -q -- "requeue orphaned building acme/software-factory#113" "$LOG" || fail "no requeue log"
  grep -F -q -- "--add-label factory:ready" "$GH_LOG" || fail "no relabel"
  [[ $(grep -c '^issue comment 113' "$GH_LOG") == 1 ]] || fail "want one comment"
}
t_untouched() {
  grep -F -q -- "requeue orphaned" "$LOG" && fail "requeued but should keep building"
  t_no_mutation
}
t_no_mutation() {
  grep -q -- '^issue edit' "$GH_LOG" && fail "label edited"
  grep -q -- '^issue comment' "$GH_LOG" && fail "commented"
  return 0
}

t_orphan() { t_setup "[]"; requeue_orphaned_building; t_requeued; }
t_branch_pr() {
  t_setup '[{"number":5,"headRefName":"factory/113-fix-x","body":""}]'
  requeue_orphaned_building; t_untouched
}
t_body_closes() {
  t_setup '[{"number":5,"headRefName":"other","body":"Closes #113"}]'
  requeue_orphaned_building; t_untouched
}
t_body_refs() {
  t_setup '[{"number":5,"headRefName":"other","body":"Refs acme/software-factory#113"}]'
  requeue_orphaned_building; t_untouched
}
t_other_number() {
  t_setup '[{"number":5,"headRefName":"factory/1130-x","body":"Closes #1131"}]'
  requeue_orphaned_building; t_requeued
}
t_dry() {
  t_setup '[]'; DRY=1; : "$DRY"
  requeue_orphaned_building
  grep -F -q -- "requeue orphaned building acme/software-factory#113" "$LOG" || fail "dry: no log"
  t_no_mutation
}

for script in watch.sh watch.new.sh; do
  for name in t_orphan t_branch_pr t_body_closes t_body_refs t_other_number t_dry; do
    rm -rf "$FACTORY_WATCH_ROOT"; mkdir -p "$FACTORY_WATCH_ROOT/state" "$FACTORY_WATCH_ROOT/work" "$FACTORY_WATCH_ROOT/orders"
    if ! (
      # shellcheck disable=SC1090
      source "$root/scripts/watcher/$script"
      "$name"
    ) >"$work/out" 2>"$work/err"; then
      printf 'FAIL: %s (%s)\n' "$name" "$script" >&2; cat "$work/err" >&2; exit 1
    fi
    printf 'ok: %s (%s)\n' "$name" "$script"
  done
done
printf 'ok: orphan building\n'
