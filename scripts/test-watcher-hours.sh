#!/usr/bin/env bash
# Offline tests for the watcher working-hours window (#587): in_hours at the
# boundaries, for FACTORY_WATCH_HOURS=08-22 and for the default 07-24.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=scripts/watcher/factory-env.sh disable=SC1091 # not in the scripts/*.sh input list
source "$here/watcher/factory-env.sh"

fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
hour=0
factory_london_hour() { printf '%d' "$hour"; }

check() { # hours hour expected(in|out)
  local got=out
  hour=$2
  if FACTORY_WATCH_HOURS=$1 factory_in_hours; then got=in; fi
  [[ $got == "$3" ]] || fail "FACTORY_WATCH_HOURS='$1' hour $2: got $got, want $3"
  printf 'ok: %s at %s is %s\n' "${1:-default}" "$2" "$3"
}

check 08-22 7 out
check 08-22 8 in
check 08-22 21 in
check 08-22 22 out
check 08-22 0 out
check "" 6 out
check "" 7 in
check "" 23 in
check 00-24 0 in
check 00-24 23 in
# Invalid values fail closed: never inside, never a wider window.
for v in 22-08 8-22x 00-25 08-08 abc; do check "$v" 12 out; done

FACTORY_WATCH_HOURS=08-22 factory_watch_hours || fail "08-22 rejected"
[[ $(FACTORY_WATCH_HOURS=08-22 factory_watch_label) == 08:00-22:00 ]] || fail "label 08-22"
[[ $(factory_watch_label) == 07:00-24:00 ]] || fail "default label"
printf 'test-watcher-hours: all passed\n'
