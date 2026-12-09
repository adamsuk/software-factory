#!/usr/bin/env bash
# Per-kind model and single agent run (#617). Offline: a fake gh, a fake claude
# adapter CLI and the fake container runtime. Covers: FACTORY_MODEL_<KIND>
# forwarding and the FACTORY_MODEL fallback; with FACTORY_SINGLE_AGENT_RUN=1 a
# run in one lane makes a job in the other lane wait for the shared lock and
# defer on timeout; with neither setting, nothing changes.
# shellcheck disable=SC2030,SC2031
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
scratch=$(mktemp -d)
trap '[[ -n ${KEEP:-} ]] || rm -rf "$scratch"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

# setup_case TAG: a watcher tree with fakes under $scratch/TAG.
setup_case() {
  local w=$scratch/$1
  mkdir -p "$w/bin" "$w/home" "$w/tmp" "$w/cache" "$w/watch/state" "$w/repo/scripts/watcher" "$w/target" "$w/calls"
  cp "$root/scripts/watcher/watch.sh" "$root/scripts/watcher/factory-env.sh" "$w/repo/scripts/watcher/"
  cp "$root/scripts/fence-untrusted.sh" "$w/repo/scripts/"
  cat > "$w/bin/gh" << 'ENDGH'
#!/bin/bash
set -u
if [[ ${1:-} == repo && ${2:-} == clone ]]; then
  dest=${4:-}
  mkdir -p "$dest/agents/roles" "$dest/scripts"
  cp "$REAL_ROOT/scripts/fence-untrusted.sh" "$REAL_ROOT/scripts/container-env.sh" "$REAL_ROOT/scripts/station-container.sh" "$dest/scripts/"
  cp -R "$REAL_ROOT/adapters" "$dest/adapters"
  cp "$REAL_ROOT/AGENTS.md" "$dest/AGENTS.md"
  git init -q -b main "$dest"
  git -C "$dest" add -A
  git -C "$dest" -c user.name=t -c user.email=t@example.com commit -q -m init
  exit 0
fi
exit 99
ENDGH
  # The fake adapter CLI records the model it was given and how long it ran.
  cat > "$w/bin/claude" << 'ENDCL'
#!/bin/bash
if [[ ${1:-} == --help ]]; then echo "--print --model --append-system-prompt --permission-mode"; exit 0; fi
cat > /dev/null
echo "${FACTORY_MODEL-UNSET}" >> "$CALLS_DIR/models"
sleep "${FAKE_RUN_SECONDS:-0}"
echo ran >> "$CALLS_DIR/claude.calls"
ENDCL
  chmod +x "$w/bin/gh" "$w/bin/claude"
  cp "$root/scripts/fixtures/fake-container-runtime.sh" "$w/bin/podman" && chmod +x "$w/bin/podman"
  printf '%s\n' '{"max_grok_build_runs_per_week":50,"max_grok_build_runs_per_day":50,"max_runs_per_loop":5}' > "$w/budget.json"
  printf '%s\n' 'review this' > "$w/prompt.txt"
  mkdir -p "$w/target/scripts" "$w/target/agents/roles"
  cp "$root/scripts/container-env.sh" "$root/scripts/station-container.sh" "$w/target/scripts/"
  cp -R "$root/adapters" "$w/target/adapters"
  cp "$root/AGENTS.md" "$w/target/AGENTS.md"
  printf '%s\n' '# role fixture' > "$w/target/agents/roles/foreman.md"
  printf '%s' "$w"
}

# in_case DIR LANE CMD...: sources watch.sh in a subshell with the fakes and
# runs CMD there. The caller's exported FACTORY_* settings pass through.
in_case() {
  local w=$1 lane=$2
  shift 2
  (
    cd "$w"
    export LANE=$lane
    export HOME="$w/home" TMPDIR="$w/tmp" XDG_CACHE_HOME="$w/cache" XDG_DATA_HOME="$w/xdg"
    export FACTORY_HOME="$w/factory-home" FACTORY_WATCH_ROOT="$w/watch" FACTORY_BUDGET_FILE="$w/budget.json"
    export FACTORY_LEDGER_FILE="$w/ledger.csv" FACTORY_CLONE_ROOT="$w/clones" FACTORY_WORKSPACE="$w/workspace"
    export FACTORY_HOME_REPO=acme/software-factory FACTORY_REPOS=acme/software-factory
    export GIT_TERMINAL_PROMPT=0 REAL_ROOT="$root" CALLS_DIR="$w/calls"
    export FACTORY_CONTAINER_IMAGE=factory-station:test FACTORY_CONTAINER_NETWORK=factory-egress-test
    export FAKE_RUNTIME_LOG="$w/calls/runtime.log" FAKE_RUNTIME_PASS="CALLS_DIR FAKE_RUN_SECONDS" CLAUDE_CODE_OAUTH_TOKEN=test-claude-token
    export FACTORY_PROVIDER=claudecode
    unset FACTORY_CONTAINER_RUNTIME FACTORY_CONTAINER_PROXY FACTORY_APPROVER_LOGIN FACTORY_BLOCKED_OWNERS GH_TOKEN GITHUB_TOKEN \
      FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE FACTORY_GH_APP_ENV_FILE \
      FACTORY_GH_APP_PRIVATE_KEY FACTORY_GH_APP_SLUG GH_APP_SLUG
    export PATH="$w/bin:/usr/bin:/bin"
    # shellcheck disable=SC1091
    source "$w/repo/scripts/watcher/watch.sh"
    # shellcheck disable=SC2034
    DRY=0
    "$@"
  )
}

run_kind() { run_grok "$1" acme/software-factory 77 25 "$2/target" "$2/prompt.txt" > "$2/out.log" 2>&1 || true; }
# job_run DIR REF: what a lane does for one job: the availability check, then the run.
job_run() { grok_job_available 1 acme/software-factory "$2" && run_grok review acme/software-factory "$2" 25 "$1/target" "$1/prompt.txt"; }
# job_check REF: the check alone; prints started, or deferred:<why>.
job_check() { if grok_job_available 1 acme/software-factory "$1"; then echo started; else echo "deferred:${GROK_BLOCK}"; fi; }
last_model() { tail -n 1 "$1/calls/models" 2>/dev/null || echo NONE; }

# --- model per kind ----------------------------------------------------------
# These kinds run through the adapter under FACTORY_PROVIDER=claudecode, so the
# model the adapter's CLI sees is what the watcher forwarded.
declare -A var=([fix]=FACTORY_MODEL_FIX [conflict]=FACTORY_MODEL_CONFLICT [review]=FACTORY_MODEL_REVIEW
  [triage]=FACTORY_MODEL_TRIAGE [plan]=FACTORY_MODEL_PLAN [foreman]=FACTORY_MODEL_FOREMAN)
for kind in fix review triage plan foreman; do
  w=$(setup_case "kind-$kind")
  in_case "$w" main run_kind "$kind" "$w"
  [[ $(last_model "$w") == UNSET ]] || fail "$kind: a model was forwarded with no setting ($(last_model "$w"))"
  FACTORY_MODEL=base in_case "$w" main run_kind "$kind" "$w"
  [[ $(last_model "$w") == base ]] || fail "$kind: FACTORY_MODEL did not fall back ($(last_model "$w"))"
  ( export "${var[$kind]}=override-$kind" FACTORY_MODEL=base; in_case "$w" main run_kind "$kind" "$w" )
  [[ $(last_model "$w") == "override-$kind" ]] || fail "$kind: ${var[$kind]} did not win ($(last_model "$w"))"
  ( export "${var[$kind]}=override-$kind"; in_case "$w" main run_kind "$kind" "$w" )
  [[ $(last_model "$w") == "override-$kind" ]] || fail "$kind: override alone not forwarded ($(last_model "$w"))"
  # Another kind's override does not leak into this one.
  other=FACTORY_MODEL_BUILD
  ( export "$other=build-model" FACTORY_MODEL=base; in_case "$w" main run_kind "$kind" "$w" )
  [[ $(last_model "$w") == base ]] || fail "$kind: another kind's override leaked ($(last_model "$w"))"
  pass "$kind: per-kind override, FACTORY_MODEL fallback, nothing forwarded by default"
done

# conflict still runs grok, not an adapter, so check what the watcher resolves.
got=$(FACTORY_MODEL_CONFLICT=c FACTORY_MODEL=base in_case "$(setup_case conflict)" main model_for_kind conflict)
[[ $got == c ]] || fail "conflict override: $got"
got=$(FACTORY_MODEL=base in_case "$(setup_case conflict2)" main model_for_kind conflict)
[[ $got == base ]] || fail "conflict fallback: $got"
pass "conflict: override and fallback resolve"

# The build kind resolves for run-work-order; empty override falls back.
w=$(setup_case resolve)
got=$(FACTORY_MODEL_BUILD=b FACTORY_MODEL=base in_case "$w" main model_for_kind build)
[[ $got == b ]] || fail "build override: $got"
got=$(FACTORY_MODEL_BUILD='' FACTORY_MODEL=base in_case "$w" main model_for_kind build)
[[ $got == base ]] || fail "empty build override should fall back: $got"
got=$(in_case "$w" main model_for_kind build)
[[ -z $got ]] || fail "no model expected by default: $got"
# shellcheck disable=SC2016
grep -Fq 'build_model=$(model_for_kind build)' "$root/scripts/watcher/watch.sh" || fail "run-work-order call site does not resolve the build model"
pass "build model resolves for run-work-order, with fallback"

# --- single agent run --------------------------------------------------------
# Two lanes share one watch root. A long run in the main lane holds the lock;
# the build lane's check waits, times out and defers, then succeeds after.
w=$(setup_case single)
two_lanes() {
  local w=$1 flag=$2
  (
    export FAKE_RUN_SECONDS=4
    [[ -z $flag ]] || export FACTORY_SINGLE_AGENT_RUN=$flag
    export FACTORY_AGENT_LOCK_WAIT=1
    in_case "$w" main job_run "$w" 1 > "$w/a.log" 2>&1 &
    a=$!
    sleep 2
        in_case "$w" build job_check 2 > "$w/b.out" 2>>"$w/b.log"
    wait "$a" || true
  )
}
two_lanes "$w" 1
[[ $(cat "$w/b.out") == deferred:lock ]] || fail "second lane was not deferred on lock timeout: $(cat "$w/b.out") $(cat "$w/b.log" 2>/dev/null)"
[[ $(wc -l < "$w/calls/claude.calls") -eq 1 ]] || fail "the first lane's run did not complete"
grep -Fq 'retry next cycle' "$w/watch/watch-build.log" 2>/dev/null || grep -Fq 'retry next cycle' "$w/b.log" || fail "no defer line logged"
# Once the first run ends the lock is free.
( export FACTORY_SINGLE_AGENT_RUN=1 FACTORY_AGENT_LOCK_WAIT=1
  in_case "$w" build job_check 3 > "$w/c.out" 2>/dev/null )
[[ $(cat "$w/c.out") == started ]] || fail "lock not released after the run"
pass "FACTORY_SINGLE_AGENT_RUN=1: the other lane waits for the shared lock and defers on timeout"

# A wait shorter than the run still succeeds when the holder finishes in time.
w=$(setup_case single-wait)
(
  export FACTORY_SINGLE_AGENT_RUN=1 FACTORY_AGENT_LOCK_WAIT=10 FAKE_RUN_SECONDS=2
  in_case "$w" main job_run "$w" 1 > "$w/a.log" 2>&1 &
  a=$!
  sleep 1
  in_case "$w" build job_check 2 > "$w/b.out" 2>/dev/null
  wait "$a" || true
)
[[ $(cat "$w/b.out") == started ]] || fail "second lane did not get the lock once the first finished: $(cat "$w/b.out")"
pass "the waiting lane proceeds when the lock frees inside the wait"

# Default: the same two lanes run side by side, no lock file, no defer.
w=$(setup_case default)
two_lanes "$w" ""
[[ $(cat "$w/b.out") == started ]] || fail "default behaviour changed: $(cat "$w/b.out")"
[[ ! -e $w/watch/state/agent-run.lock ]] || fail "a lock file was made without FACTORY_SINGLE_AGENT_RUN"
w2=$(setup_case default0)
two_lanes "$w2" 0
[[ $(cat "$w2/b.out") == started && ! -e $w2/watch/state/agent-run.lock ]] || fail "FACTORY_SINGLE_AGENT_RUN=0 changed behaviour"
pass "defaults unchanged: no lock, no defer"

# The recheck after the lock wait and the lock release on failed builds.
grep -Fq 'appeared while waiting for the agent run lock' "$root/scripts/watcher/watch.sh" || fail "no PAUSE recheck after the lock wait"
grep -Fq 'after waiting for the agent run lock' "$root/scripts/watcher/watch.sh" || fail "no budget recheck after the lock wait"
[[ $(grep -c 'AGENT_LOCK_KEEP=0' "$root/scripts/watcher/watch.sh") -ge 5 ]] || fail "failed foreman or rejected order does not release the lock"
# Documented limits: conflict (Grok) and build (run-work-order) do not consume the model.
grep -Fq 'CONFLICT` runs always use Grok' "$root/scripts/watcher/README.md" || fail "conflict limitation not documented"
pass "lock recheck and release paths present"

echo "all per-kind model and single-run tests passed"
