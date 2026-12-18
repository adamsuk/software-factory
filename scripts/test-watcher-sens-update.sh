#!/usr/bin/env bash
# Offline tests for keeping sensitive PRs up to date as the bot (#773).
# Sources scripts/watcher/watch.sh with merge_gate, the clone and Grok stubbed;
# git runs against local repos and gh is a fake that logs its token and args.
# shellcheck disable=SC2034 # globals read by the sourced watcher
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

export FACTORY_WATCH_ROOT="$work/root"
export FACTORY_BUDGET_FILE="$work/budget.json"
export FACTORY_LEDGER_FILE="$work/ledger.csv"
export FACTORY_HOME_REPO=acme/software-factory
export FACTORY_REPOS="acme/software-factory"
unset FACTORY_BLOCKED_OWNERS
export GH_LOG="$work/gh.log"
mkdir -p "$work/bin"
cat > "$work/bin/gh" << 'ENDGH'
#!/bin/bash
printf 'token=%s %s\n' "${GH_TOKEN:-}" "$*" >> "${GH_LOG:?}"
exit 0
ENDGH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"
# shellcheck disable=SC2034
BUDGET="$FACTORY_BUDGET_FILE"
STATE="${FACTORY_WATCH_ROOT}/state"
WORK="${FACTORY_WATCH_ROOT}/work"
# shellcheck disable=SC2034
LOG="${FACTORY_WATCH_ROOT}/watch.log"

# shellcheck source=scripts/watcher/watch.sh disable=SC1091
source "$here/watcher/watch.sh"
export PATH="$work/bin:$PATH"
mkdir -p "$STATE" "$WORK"
# shellcheck disable=SC2034
DRY=0
NEEDS="$work/needs.md"
: > "$NEEDS"
notify_event() { :; }

H=1111111111111111111111111111111111111111
B=2222222222222222222222222222222222222222
REPO=acme/software-factory
PR_IDS=("$REPO|7")

# Test knobs. FILES is the PR's file list (status<TAB>name).
T_MERGE=BEHIND T_IR=PASS T_VERDICT=ok T_PROT=n T_FILES=$'added\ttests/test_x.py'
merge_gate() {
  reset_gate
  GATE_REPO=$1 GATE_PR=$2 GATE_SHA=$H GATE_SHORT=${H:0:7} GATE_BASE_SHA=$B
  GATE_MERGE=$T_MERGE GATE_IR=$T_IR GATE_VERDICT=$T_VERDICT GATE_PROTECTED=$T_PROT
  GATE_BRANCH=factory/7-x GATE_URL=u
  return 0
}
fetch_files() { printf '%s\n' "$T_FILES" > "$work/files.tsv"; printf '%s' "$work/files.tsv"; }
path_is_protected() { [[ $1 == AGENTS.md || $1 == scripts/watcher/* ]]; }

reset_state() { rm -f "$STATE"/sensupd-* "$STATE"/conflict-* "$STATE"/crconflict-*; : > "$GH_LOG"; : > "$NEEDS"; }
nupdates() { grep -c 'update-branch' "$GH_LOG" || true; }

# --- group split ---
T_PROT=n; T_FILES=$'added\ttests/test_x.py'
merge_gate "$REPO" 7; pr_sensitive_group "$REPO" 7 && [[ $PR_SENS_GROUP == A ]] || fail "test-only PR is not group A"
T_PROT=n; T_FILES=$'added\t.github/workflows/ci.yml'
merge_gate "$REPO" 7; pr_sensitive_group "$REPO" 7 && [[ $PR_SENS_GROUP == B ]] || fail "CI PR is not group B"
T_PROT=n; T_FILES=$'modified\tuv.lock'
merge_gate "$REPO" 7; pr_sensitive_group "$REPO" 7 && [[ $PR_SENS_GROUP == B ]] || fail "lockfile PR is not group B"
T_PROT=y; T_FILES=$'modified\ttests/test_x.py'
merge_gate "$REPO" 7; pr_sensitive_group "$REPO" 7 && [[ $PR_SENS_GROUP == B ]] || fail "protected PR is not group B"
T_PROT=n; T_FILES=$'added\tsrc/a.py'
merge_gate "$REPO" 7; ! pr_sensitive_group "$REPO" 7 || fail "ordinary PR counted as sensitive"

# --- BEHIND updates ---
export GH_TOKEN=ghs_apptoken
T_MERGE=BEHIND T_PROT=n T_VERDICT=ok

reset_state; T_FILES=$'added\ttests/test_x.py' T_IR=none
step_sensitive_update
(( $(nupdates) == 1 )) || fail "group A BEHIND not updated whatever the verdict"
grep -q "token=ghs_apptoken api -X PUT repos/${REPO}/pulls/7/update-branch -f expected_head_sha=${H}" "$GH_LOG" \
  || fail "update did not use the App token and expected_head_sha: $(cat "$GH_LOG")"
step_sensitive_update
(( $(nupdates) == 1 )) || fail "updated twice for one head and base pair"
B=3333333333333333333333333333333333333333
step_sensitive_update
(( $(nupdates) == 2 )) || fail "new base did not allow a fresh update"
B=2222222222222222222222222222222222222222

reset_state; T_FILES=$'modified\tuv.lock' T_IR=PASS
step_sensitive_update
(( $(nupdates) == 1 )) || fail "group B PASS+green BEHIND not updated"
step_sensitive_update
(( $(nupdates) == 1 )) || fail "group B updated twice"

reset_state; T_IR=FIX
step_sensitive_update
(( $(nupdates) == 0 )) || fail "group B without PASS was updated"
T_IR=none
step_sensitive_update
(( $(nupdates) == 0 )) || fail "group B with no verdict was updated"
T_IR=PASS
for v in bad pending; do
  T_VERDICT=$v; step_sensitive_update
  (( $(nupdates) == 0 )) || fail "updated with $v checks"
done
T_VERDICT=ok
T_FILES=$'added\ttests/test_x.py'; T_VERDICT=pending
step_sensitive_update
(( $(nupdates) == 0 )) || fail "group A updated with pending checks"
T_VERDICT=ok

reset_state; T_FILES=$'added\tsrc/a.py'
step_sensitive_update
(( $(nupdates) == 0 )) || fail "non-sensitive PR updated"
T_FILES=$'modified\tuv.lock' T_MERGE=CLEAN
step_sensitive_update
(( $(nupdates) == 0 )) || fail "CLEAN PR updated"
T_MERGE=BEHIND; GH_TOKEN=ghp_person
step_sensitive_update
(( $(nupdates) == 0 )) || fail "updated without the App token"
grep -q 'no App token' "$NEEDS" || fail "BEHIND without the App token was skipped silently"
GH_TOKEN=ghs_apptoken

# --- DIRTY: CHANGELOG-only resolve and others, with real git ---
origin="$work/origin.git"
mk_repo() {
  rm -rf "$origin" "$work/seed"
  git init -q --bare -b main "$origin"
  git clone -q "$origin" "$work/seed" 2>/dev/null
  (
    cd "$work/seed"
    git config user.email t@t; git config user.name t
    printf '# Changelog\n\n## 2026-12-01\n\n- base\n' > CHANGELOG.md
    printf 'one\n' > other.txt
    printf 'a\nb\nc\nd\ne\n' > pr_file.txt
    git add . && git commit -q -m base && git push -q origin main
    git checkout -q -b factory/7-x
    printf '# Changelog\n\n## 2026-12-17\n\n- pr entry\n\n## 2026-12-01\n\n- base\n' > CHANGELOG.md
    printf 'A\nb\nc\nd\ne\n' > pr_file.txt
    git commit -q -am pr && git push -q origin factory/7-x
    git checkout -q main
    printf '# Changelog\n\n## 2026-12-16\n\n- main entry\n\n## 2026-12-01\n\n- base\n' > CHANGELOG.md
    if [[ ${1:-} == other ]]; then printf 'two\n' > other.txt; printf 'X\nb\nc\nd\ne\n' > pr_file.txt; fi
    if [[ ${1:-} == merged ]]; then printf 'a\nb\nc\nd\nE\n' > pr_file.txt; fi
    git commit -q -am main && git push -q origin main
  )
}
ensure_work_clone() {
  local d="$work/clone"
  rm -rf "$d"
  git clone -q "$origin" "$d" 2>/dev/null
  git -C "$d" config user.email t@t; git -C "$d" config user.name t
  printf '%s' "$d"
}
grok_job_available() { return 0; }
mark_grok_job() { :; }
# shellcheck disable=SC2329 # called indirectly by the sourced watcher (step_conflict_fallback)
run_grok() {
  local dir=$5
  printf '# Changelog\n\n## 2026-12-17\n\n- pr entry\n\n## 2026-12-16\n\n- main entry\n\n## 2026-12-01\n\n- base\n' > "$dir/CHANGELOG.md"
  return 0
}
T_MERGE=DIRTY T_FILES=$'modified\tCHANGELOG.md\nmodified\tpr_file.txt'
dirty_head() { git -C "$origin" rev-parse factory/7-x; }

mk_repo; reset_state; T_IR=none T_PROT=n T_FILES=$'modified\tCHANGELOG.md\nmodified\ttests/test_pr.py'
start=$(dirty_head)
step_conflict_fallback
[[ $(dirty_head) != "$start" ]] || fail "group A CHANGELOG-only conflict was not resolved and pushed"
grep -q 'coderabbitai' "$GH_LOG" && fail "group A got a CodeRabbit command"
[[ $(git -C "$origin" show factory/7-x:pr_file.txt) == $'A\nb\nc\nd\ne' ]] || fail "PR file changed by the resolve"

mk_repo; reset_state; T_IR=PASS T_PROT=y T_FILES=$'modified\tCHANGELOG.md\nmodified\tpr_file.txt\nmodified\tAGENTS.md'
start=$(dirty_head)
step_conflict_fallback
[[ $(dirty_head) != "$start" ]] || fail "group B PASS CHANGELOG-only conflict was not resolved"

mk_repo; reset_state; T_IR=FIX
start=$(dirty_head)
step_conflict_fallback
[[ $(dirty_head) == "$start" ]] || fail "group B without PASS was pushed"
grep -q 'No independent PASS' "$NEEDS" || fail "group B without PASS did not record needs-scott"

mk_repo merged; reset_state; T_IR=PASS
start=$(dirty_head)
step_conflict_fallback
[[ $(dirty_head) != "$start" ]] || fail "clean auto-merge of a PR file also changed on main was not pushed"
[[ $(git -C "$origin" show factory/7-x:pr_file.txt) == $'A\nb\nc\nd\nE' ]] || fail "auto-merged PR file not kept"

mk_repo merged; reset_state; T_IR=PASS
start=$(dirty_head)
run_grok_orig=$(declare -f run_grok)
run_grok() {
  local dir=$5
  printf '# Changelog\n\n## 2026-12-17\n\n- pr entry\n\n## 2026-12-16\n\n- main entry\n\n## 2026-12-01\n\n- base\n' > "$dir/CHANGELOG.md"
  printf 'tampered\n' > "$dir/pr_file.txt"
  git -C "$dir" add pr_file.txt
  return 0
}
step_conflict_fallback
[[ $(dirty_head) == "$start" ]] || fail "resolve that changed a PR file was pushed"
grep -q 'outside CHANGELOG.md' "$NEEDS" || fail "changed PR file was not reported"
[[ $(git -C "$work/clone" rev-parse HEAD) == "$start" ]] || fail "clone not reset after the refused push"
eval "$run_grok_orig"

mk_repo other; reset_state; T_IR=PASS T_PROT=y T_FILES=$'modified\tCHANGELOG.md\nmodified\tpr_file.txt\nmodified\tAGENTS.md'
start=$(dirty_head)
step_conflict_fallback
[[ $(dirty_head) == "$start" ]] || fail "non-CHANGELOG conflict was pushed"
grep -q 'pr_file.txt' "$NEEDS" || fail "needs-scott did not name the conflicting file"
grep -q 'require_last_push_approval' "$NEEDS" || fail "needs-scott did not warn about maintainer pushes"

mk_repo other; reset_state; T_IR=none T_PROT=n T_FILES=$'modified\tCHANGELOG.md\nmodified\ttests/test_pr.py'
start=$(dirty_head)
step_conflict_fallback
[[ $(dirty_head) == "$start" ]] || fail "group A non-CHANGELOG conflict was pushed"
grep -q 'pr_file.txt' "$NEEDS" || fail "group A needs-scott did not name the file"

# No App token: the old needs-scott hand-off with the same key, no push.
for grp in "A|none|n|modified\ttests/test_pr.py" "B|PASS|y|modified\tAGENTS.md"; do
  IFS='|' read -r _ ir prot files <<< "$grp"
  mk_repo; reset_state; GH_TOKEN=ghp_person
  T_IR=$ir T_PROT=$prot T_FILES=$'modified\tCHANGELOG.md\n'"$(printf "%b" "$files")"
  start=$(dirty_head)
  step_conflict_fallback
  [[ $(dirty_head) == "$start" ]] || fail "pushed without the App token"
  [[ -e ${STATE}/crconflict-sens-$(repo_slug "$REPO")-7-${H}-${B} ]] || fail "no crconflict-sens hand-off without the App token"
done
GH_TOKEN=ghs_apptoken

printf 'PASS: test-watcher-sens-update\n'
