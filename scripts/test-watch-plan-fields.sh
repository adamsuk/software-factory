#!/usr/bin/env bash
# The planner prompt and the intake brief ask for Size and done-checks (#618).
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
fail() { echo "FAIL: $*" >&2; exit 1; }

plan=$(sed -n '/^step_plan()/,/^}/p' "$root/scripts/watcher/watch.sh")
[[ -n $plan ]] || fail "step_plan not found"
grep -F -q "'Size: S' or 'Size: M'" <<< "$plan" || fail "planner prompt lacks Size line"
grep -F -q "'- [ ]' done-checks" <<< "$plan" || fail "planner prompt lacks done-checks"
grep -F -q '(new)' <<< "$plan" || fail "planner prompt lacks (new) marker"

intake=$root/agents/roles/intake.md
grep -F -q '<!-- factory:proposal -->' "$intake" || fail "intake lacks proposal marker"
grep -F -q "Propose, don't just ask" "$intake" || fail "intake lacks propose step"
grep -F -q 'edit the body as the App' "$intake" || fail "intake lacks App body edit"
echo "ok: watch-plan-fields"
