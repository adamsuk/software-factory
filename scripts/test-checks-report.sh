#!/usr/bin/env bash
# checks_report keeps only the latest run per check (#624). Offline.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# shellcheck source=/dev/null
source "$here/watcher/watch.sh"

failures=0
check() { # name expected rollup-json
  local got
  got=$(printf '%s' "$3" | checks_report)
  if [[ $got == "$2"* ]]; then printf 'ok: %s\n' "$1"
  else printf 'FAIL: %s: want %s, got %s\n' "$1" "$2" "$got" >&2; failures=$((failures+1)); fi
}

check "older failure, newer success is ok" $'ok\t1/1 ok' '[
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-12-09T10:00:00Z","completedAt":"2026-12-09T10:05:00Z"},
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-12-09T10:10:00Z","completedAt":"2026-12-09T10:15:00Z"}]'
check "newest success listed first still ok" $'ok\t1/1 ok' '[
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-12-09T10:10:00Z","completedAt":"2026-12-09T10:15:00Z"},
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-12-09T10:00:00Z","completedAt":"2026-12-09T10:05:00Z"}]'
check "newest failure after older success is fail" $'fail\t0/1 ok, 1 bad' '[
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"SUCCESS","completedAt":"2026-12-09T10:05:00Z"},
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"FAILURE","completedAt":"2026-12-09T10:15:00Z"}]'
check "newest in progress is pending" $'pending\t0/1 ok, 1 pending' '[
 {"__typename":"CheckRun","name":"T","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-12-09T10:00:00Z","completedAt":"2026-12-09T10:05:00Z"},
 {"__typename":"CheckRun","name":"T","status":"IN_PROGRESS","conclusion":null,"startedAt":"2026-12-09T10:10:00Z","completedAt":null}]'
check "status contexts dedupe by context" $'ok\t1/1 ok' '[
 {"__typename":"StatusContext","context":"x","state":"FAILURE","startedAt":"2026-12-09T10:00:00Z"},
 {"__typename":"StatusContext","context":"x","state":"SUCCESS","startedAt":"2026-12-09T10:10:00Z"}]'
check "different checks are counted separately" $'fail\t1/2 ok, 1 bad' '[
 {"__typename":"CheckRun","name":"A","status":"COMPLETED","conclusion":"SUCCESS","completedAt":"2026-12-09T10:05:00Z"},
 {"__typename":"CheckRun","name":"B","status":"COMPLETED","conclusion":"FAILURE","completedAt":"2026-12-09T10:05:00Z"}]'
check "empty rollup" $'empty\tnone' '[]'

((failures == 0)) || exit 1
