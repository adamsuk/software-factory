#!/usr/bin/env bash
# The build lane's LOOP_CAP comes from .max_builds_per_cycle (default 1,
# non-numbers 1); the main lane's still comes from .max_runs_per_loop (#610).
# Offline: extracts refresh_counts from watch.sh and stubs its helpers.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
src=$here/watcher/watch.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

awk '/^refresh_counts\(\)/ {p=1} p {print} p && /^\}/ {exit}' "$src" > "$work/fn.sh"
[[ -s $work/fn.sh ]] || fail "refresh_counts not found in watch.sh"
# shellcheck disable=SC1091
source "$work/fn.sh"
# shellcheck disable=SC2034
refresh_clock() { WEEK_START=2026-01-01; TODAY_UTC=2026-01-02; }
count_ledger() { printf '0'; }

BUDGET=$work/budget.json
cap() { # lane budget-json
  # shellcheck disable=SC2034
  LANE=$1
  printf '%s' "$2" > "$BUDGET"
  refresh_counts
  printf '%s' "$LOOP_CAP"
}
check() { # name want got
  [[ $3 == "$2" ]] || fail "$1: want $2, got $3"
  pass "$1"
}

check "build lane default is 1" 1 "$(cap build '{"max_runs_per_loop":4}')"
check "build lane reads max_builds_per_cycle" 3 "$(cap build '{"max_builds_per_cycle":3,"max_runs_per_loop":1}')"
check "build lane non-number is 1" 1 "$(cap build '{"max_builds_per_cycle":"lots","max_runs_per_loop":4}')"
check "build lane negative is 1" 1 "$(cap build '{"max_builds_per_cycle":-2}')"
check "main lane reads max_runs_per_loop" 4 "$(cap main '{"max_runs_per_loop":4,"max_builds_per_cycle":2}')"
check "main lane default is 1" 1 "$(cap main '{"max_builds_per_cycle":5}')"
