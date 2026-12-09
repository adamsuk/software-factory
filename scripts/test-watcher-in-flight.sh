#!/usr/bin/env bash
# Offline tests for the watcher build in-flight cap.
# A fake gh is first on PATH. This suite does not use the network.
# It sources scripts/watcher/watch.sh and scripts/watcher/watch.new.sh.
# Existing scripts/test-watcher-dismiss.sh is left unchanged.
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
export FACTORY_REPOS="acme/software-factory acme/gh-factory"
export FACTORY_APPROVER_LOGIN=acme
unset FACTORY_BLOCKED_OWNERS
export GH_ROOT="$work/gh"
export GH_LOG="$work/gh.log"
# The watcher sets these when sourced. t_budget also runs before that.
BUDGET="$FACTORY_BUDGET_FILE"
STATE="${FACTORY_WATCH_ROOT}/state"
WORK="${FACTORY_WATCH_ROOT}/work"
LOG="${FACTORY_WATCH_ROOT}/watch.log"

mkdir -p "$work/bin" "$GH_ROOT"
cat > "$work/bin/gh" << 'ENDGH'
#!/bin/bash
set -u
printf '%s\n' "$*" >> "${GH_LOG:?}"

cmd=${1:-}
shift || true
case "$cmd" in
  issue)
    sub=${1:-}
    shift || true
    case "$sub" in
      list)
        repo="" label="" limit=""
        while [[ $# -gt 0 ]]; do
          case "$1" in
            -R|--repo) repo=$2; shift 2 ;;
            --label) label=$2; shift 2 ;;
            --limit) limit=$2; shift 2 ;;
            --json) shift 2 ;;
            *) shift ;;
          esac
        done
        slug=${repo//\//_}
        if [[ -f $GH_ROOT/issues/${slug}.json ]]; then
          # --label and --limit are honoured only when given.
          jq --arg l "$label" --arg n "$limit" '
            (if $l == "" then . else map(select(any(.labels[]?; .name == $l))) end)
            | (if $n == "" then . else .[:($n | tonumber)] end)
          ' "$GH_ROOT/issues/${slug}.json"
        else
          printf '%s\n' '[]'
        fi
        ;;
      view)
        num=${1:-}
        shift || true
        repo="" filter=""
        while [[ $# -gt 0 ]]; do
          case "$1" in
            -R|--repo) repo=$2; shift 2 ;;
            --jq) filter=$2; shift 2 ;;
            --json) shift 2 ;;
            *) shift ;;
          esac
        done
        slug=${repo//\//_}
        file="$GH_ROOT/issue/${slug}_${num}.json"
        [[ -f $file ]] || exit 1
        if [[ -n $filter ]]; then
          jq -r "$filter" "$file"
        else
          cat "$file"
        fi
        ;;
      edit) exit 0 ;;
      *) echo "fake gh: unhandled issue $sub" >&2; exit 99 ;;
    esac
    ;;
  pr)
    echo "fake gh: pr view has no fixture" >&2
    exit 1
    ;;
  repo)
    sub=${1:-}
    shift || true
    if [[ $sub == clone ]]; then
      dest=${2:-}
      [[ -n $dest ]] || exit 99
      mkdir -p "$dest"
      git init -q "$dest"
      git -C "$dest" checkout -q -B main
      git -C "$dest" -c user.email=factory@example.com -c user.name=factory commit --allow-empty -q -m init
      exit 0
    fi
    echo "fake gh: unhandled repo $sub" >&2
    exit 99
    ;;
  *)
    echo "fake gh: unhandled $cmd" >&2
    exit 99
    ;;
esac
ENDGH
chmod +x "$work/bin/gh"
for cmd in curl wget ssh; do
  cat > "$work/bin/$cmd" << EOF
#!/bin/sh
echo "refusing $cmd" >&2
exit 99
EOF
  chmod +x "$work/bin/$cmd"
done
export PATH="$work/bin:$PATH"

t_budget() {
  local cap=$1
  if [[ $cap == unset ]]; then
    jq -n '{max_grok_build_runs_per_week:20,max_grok_build_runs_per_day:20,max_runs_per_loop:5,max_coderabbit_requests_per_hour:8,focus_issues:[],merge_protected_issues:[]}' \
      > "$BUDGET"
  else
    jq -n --argjson cap "$cap" \
      '{max_grok_build_runs_per_week:20,max_grok_build_runs_per_day:20,max_runs_per_loop:5,max_coderabbit_requests_per_hour:8,max_issues_in_flight:$cap,focus_issues:[],merge_protected_issues:[]}' \
      > "$BUDGET"
  fi
}

t_issues() {
  local repo=$1 dest
  dest="$GH_ROOT/issues/${repo//\//_}.json"
  mkdir -p "$GH_ROOT/issues"
  cat > "$dest"
}

t_ready_issue() {
  mkdir -p "$GH_ROOT/issue"
  jq -n '{comments:[],labels:[{name:"factory:ready"}]}' \
    > "$GH_ROOT/issue/acme_software-factory_199.json"
}

t_logged() {
  grep -F -q -- "$1" "$LOG" || fail "log missing: $1"
}

t_not_logged() {
  if grep -F -q -- "$1" "$LOG"; then
    fail "log unexpectedly has: $1"
  fi
}

t_claimed() {
  grep -F -q -- "--add-label factory:building" "$GH_LOG" || fail "expected a build claim (${1})"
}

t_not_claimed() {
  if grep -F -q -- "--add-label factory:building" "$GH_LOG"; then
    fail "build claimed (${1})"
  fi
}

# The sourced watcher reads these. A read here keeps shellcheck from
# treating the assignments as unused.
t_watcher_globals() {
  : "${DRY-0}" "${GROK_USED-0}" "${GROK_RESERVED-0}" "${PR_IDS[*]-}" "${ISSUE_CACHE-}" "${CYCLE_DIR-}"
}

t_claim() {
  local expect=$1 rc=0
  claim_build_issue acme/software-factory 199 || rc=$?
  [[ $rc == "$expect" ]] || fail "claim rc=${rc} want ${expect}"
}

t_clear() {
  : > "$GH_LOG"
  : > "$LOG"
}

# Open in-flight labels count. Closed issues and other factory:* labels do not.
# One issue with two in-flight labels counts once. The two repos are summed.
# Expected total building gate review merge: 7 1 1 2 4
#   software-factory: building, gate, review, merge, review+merge, merge (no state)
#   gh-factory: merge
#   excluded: closed merge, closed building, ready, triage, blocked, release,
#   done, factory:merging, and the other repo's ready issue
t_merge_counted() {
  t_issues acme/software-factory << 'EOF'
[
  {"number":1,"state":"OPEN","labels":[{"name":"factory:building"}]},
  {"number":2,"state":"open","labels":[{"name":"factory:gate"}]},
  {"number":3,"state":"OPEN","labels":[{"name":"factory:review"}]},
  {"number":4,"state":"OPEN","labels":[{"name":"factory:merge"}]},
  {"number":5,"state":"CLOSED","labels":[{"name":"factory:merge"}]},
  {"number":6,"state":"OPEN","labels":[{"name":"factory:ready"}]},
  {"number":7,"state":"OPEN","labels":[{"name":"factory:triage"}]},
  {"number":8,"state":"OPEN","labels":[{"name":"factory:blocked"}]},
  {"number":9,"state":"OPEN","labels":[{"name":"factory:release"}]},
  {"number":10,"state":"OPEN","labels":[{"name":"factory:done"}]},
  {"number":11,"state":"OPEN","labels":[{"name":"factory:review"},{"name":"factory:merge"}]},
  {"number":12,"labels":[{"name":"factory:merge"}]},
  {"number":13,"state":"closed","labels":[{"name":"factory:building"}]},
  {"number":14,"state":"OPEN","labels":[{"name":"factory:merging"}]}
]
EOF
  t_issues acme/gh-factory << 'EOF'
[
  {"number":20,"state":"OPEN","labels":[{"name":"factory:merge"}]},
  {"number":21,"state":"OPEN","labels":[{"name":"factory:ready"}]}
]
EOF
  local got
  got=$(count_open_in_flight) || fail "count_open_in_flight failed"
  [[ $got == "7 1 1 2 4" ]] || fail "count got '${got}' want '7 1 1 2 4'"
}

# Two merge issues, one in each repo, fill a cap of 2. The claim is refused
# and the skip line shows the split, including a zero for the other labels.
t_merge_only_blocks() {
  t_budget 2
  t_ready_issue
  t_issues acme/software-factory << 'EOF'
[{"number":1,"state":"OPEN","labels":[{"name":"factory:merge"}]}]
EOF
  t_issues acme/gh-factory << 'EOF'
[{"number":2,"state":"OPEN","labels":[{"name":"factory:merge"}]}]
EOF
  t_clear
  t_claim 4
  t_not_claimed "merge-only at cap"
  t_logged "in flight 2 >= max_issues_in_flight 2"
  t_logged "building 0, gate 0, review 0, merge 2"
}

# One merge issue is under a cap of 2, so the ready issue is claimed.
t_below_cap_claims() {
  t_budget 2
  t_ready_issue
  t_issues acme/software-factory << 'EOF'
[{"number":1,"state":"OPEN","labels":[{"name":"factory:merge"}]}]
EOF
  rm -f "$GH_ROOT/issues/acme_gh-factory.json"
  t_clear
  t_claim 0
  t_claimed "one merge under cap 2"
  t_not_logged "in flight"
}

# 0 and a missing key both mean no cap, even when merge issues are open.
t_cap_zero_and_unset() {
  t_ready_issue
  t_issues acme/software-factory << 'EOF'
[
  {"number":1,"state":"OPEN","labels":[{"name":"factory:merge"}]},
  {"number":2,"state":"OPEN","labels":[{"name":"factory:merge"}]},
  {"number":3,"state":"OPEN","labels":[{"name":"factory:merge"}]}
]
EOF
  rm -f "$GH_ROOT/issues/acme_gh-factory.json"
  t_budget 0
  t_clear
  t_claim 0
  t_claimed "cap 0"
  t_not_logged "in flight"
  t_budget unset
  t_clear
  t_claim 0
  t_claimed "cap unset"
  t_not_logged "in flight"
}

# At the cap, review, fix, merge, and the CodeRabbit steps still run.
# Only step_build stops, and it does not claim.
t_steps_still_run() {
  local matches
  t_budget 2
  t_ready_issue
  t_issues acme/software-factory << 'EOF'
[{"number":1,"state":"OPEN","labels":[{"name":"factory:merge"}]}]
EOF
  t_issues acme/gh-factory << 'EOF'
[{"number":2,"state":"OPEN","labels":[{"name":"factory:merge"}]}]
EOF
  ISSUE_CACHE="$STATE/issues.jsonl"
  jq -nc --arg body $'Target repo: acme/software-factory\n' \
    '{repo:"acme/software-factory",number:199,title:"t",body:$body,createdAt:"2026-11-01T00:00:00Z",labels:[{name:"factory:ready"}]}' \
    > "$ISSUE_CACHE"
  PR_IDS=("acme/software-factory|11")
  CYCLE_DIR=$(mktemp -d "${STATE}/cycle.XXXXXX")
  DRY=0
  GROK_USED=0
  GROK_RESERVED=0
  t_watcher_globals
  t_clear
  step_merge || fail "step_merge stopped at the cap"
  step_cr_autopilot || fail "step_cr_autopilot stopped at the cap"
  step_cr_review_resume || fail "step_cr_review_resume stopped at the cap"
  step_cr_conflict_comment || fail "step_cr_conflict_comment stopped at the cap"
  step_cr_fix_comment || fail "step_cr_fix_comment stopped at the cap"
  step_conflict_fallback || fail "step_conflict_fallback stopped at the cap"
  step_independent_review || fail "step_independent_review stopped at the cap"
  step_fix_fallback || fail "step_fix_fallback stopped at the cap"
  step_build || fail "step_build returned an error at the cap"
  t_logged "PR acme/software-factory#11 gate=error pr view failed"
  t_logged "autopilot skip acme/software-factory#11: pr view failed"
  t_logged "crresume skip acme/software-factory#11: pr view failed"
  t_logged "crconflict skip acme/software-factory#11: pr view failed"
  t_logged "crfix skip acme/software-factory#11: pr view failed"
  t_logged "conflict fallback skip acme/software-factory#11: pr view failed"
  t_logged "independent review skip acme/software-factory#11: pr view failed"
  t_logged "fix fallback skip acme/software-factory#11: pr view failed"
  t_logged "build stop acme/software-factory#199: in-flight cap"
  t_logged "building 0, gate 0, review 0, merge 2"
  t_not_claimed "steps at cap"
  matches=$(compgen -G "${WORK}/sf-main.*" || true)
  [[ -z $matches ]] || fail "in-flight cap left a software-factory clone: ${matches}"
}

# The cap helper is only called from the build claim, and the claim is only
# called from step_build. The cycle still names the other steps.
t_cap_only_build() {
  local calls claims step
  calls=$(grep -n 'count_open_in_flight' "$script" \
    | grep -vE '^[[:digit:]]+:[[:space:]]*#' \
    | grep -v 'count_open_in_flight()' || true)
  [[ $(printf '%s\n' "$calls" | grep -c 'count_open_in_flight') -eq 1 ]] \
    || fail "count_open_in_flight call sites: ${calls}"
  # Literal text of the claim's command substitution. Not expanded here.
  # shellcheck disable=SC2016
  printf '%s\n' "$calls" | grep -F -q 'split=$(count_open_in_flight)' \
    || fail "count is not only the claim read: ${calls}"
  claims=$(grep -n 'claim_build_issue "' "$script" || true)
  [[ $(printf '%s\n' "$claims" | grep -c 'claim_build_issue') -eq 1 ]] \
    || fail "claim_build_issue call sites: ${claims}"
  for step in step_merge step_cr_autopilot step_cr_review_resume \
    step_cr_conflict_comment step_cr_fix_comment step_independent_review \
    step_fix_fallback step_build; do
    grep -F -q "${step} || log" "$script" || fail "cycle does not call ${step}"
  done
}

# 400 unrelated open issues come first; the in-flight ones are past 300.
t_beyond_300() {
  jq -n '[range(1;401) | {number:., state:"OPEN", labels:[{name:"bug"}]}]
    + [{number:901,state:"OPEN",labels:[{name:"factory:building"}]},
       {number:902,state:"OPEN",labels:[{name:"factory:review"},{name:"factory:merge"}]}]' \
    | t_issues acme/software-factory
  rm -f "$GH_ROOT/issues/acme_gh-factory.json"
  local got
  got=$(count_open_in_flight) || fail "count_open_in_flight failed"
  [[ $got == "2 1 0 1 1" ]] || fail "count got '${got}' want '2 1 0 1 1'"
}

run_case() {
  local script=$1 name=$2 err out
  err="$work/stderr.txt"
  out="$work/stdout.txt"
  : > "$GH_LOG"
  rm -rf "$GH_ROOT" "$FACTORY_WATCH_ROOT"
  mkdir -p "$GH_ROOT" "$FACTORY_WATCH_ROOT/state" "$FACTORY_WATCH_ROOT/work" "$FACTORY_WATCH_ROOT/orders"
  t_budget 0
  if ! (
    # shellcheck disable=SC1090
    source "$script"
    t_watcher_globals
    "$name"
  ) >"$out" 2>"$err"; then
    printf 'FAIL: %s (%s)\n' "$name" "$(basename "$script")" >&2
    cat "$err" >&2
    exit 1
  fi
  printf 'ok: %s (%s)\n' "$name" "$(basename "$script")"
}

cases=(
  t_merge_counted
  t_merge_only_blocks
  t_below_cap_claims
  t_cap_zero_and_unset
  t_steps_still_run
  t_cap_only_build
  t_beyond_300
)
# shellcheck disable=SC2066  # one script, two lanes (#520)
for script in "$root/scripts/watcher/watch.sh"; do
  for name in "${cases[@]}"; do
    run_case "$script" "$name"
  done
done
printf 'ok: in-flight cap\n'
