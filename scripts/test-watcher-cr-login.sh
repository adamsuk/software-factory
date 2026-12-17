#!/usr/bin/env bash
# Offline tests for @coderabbitai triggers on a bot-only watcher in
# scripts/watcher/watch.sh. CodeRabbit ignores bot accounts (#209), so
# triggers post with the host's personal gh login. The compose watcher has
# none (containers/watcher/entrypoint.sh), and every trigger used to fail
# each cycle ("comment failed"). With no personal login a trigger is now
# skipped (return 2, like the hourly cap), recorded once per PR and command
# in needs-scott, and other comments still post with the App token.
# A fake gh is first on PATH. Nothing contacts GitHub. ShellCheck covers this file.
# shellcheck disable=SC2016  # single quotes are deliberate: code is evaluated by a child shell, backticks are literal
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
script="$root/scripts/watcher/watch.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
pass() { echo "ok: $tname"; }

export FACTORY_BUDGET_FILE="$work/budget.json"
export FACTORY_LEDGER_FILE="$work/ledger.csv"
export FACTORY_HOME_REPO=acme/software-factory
export FACTORY_REPOS="acme/software-factory"
unset FACTORY_BLOCKED_OWNERS FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE GH_TOKEN CR_PERSONAL_LOGIN
export LANE=main
mkdir -p "$work/bin"
printf '%s\n' '{"max_grok_build_runs_per_week":20,"max_grok_build_runs_per_day":20,"max_runs_per_loop":5,"max_coderabbit_requests_per_hour":8}' > "$FACTORY_BUDGET_FILE"

# The fake gh logs every call. `auth token` succeeds only when FAKE_LOGIN=1,
# and only when GH_TOKEN is not set (the trigger path unsets it).
cat > "$work/bin/gh" << 'ENDGH'
#!/bin/bash
printf 'GH_TOKEN=%s %s\n' "${GH_TOKEN:-}" "$*" >> "${GH_LOG:?}"
case "$*" in
  "auth token") [[ ${FAKE_LOGIN:-0} == 1 && -z ${GH_TOKEN:-} ]] && { echo gho_fake; exit 0; }; exit 1 ;;
esac
exit 0
ENDGH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

# Runs the given shell snippet with watch.sh sourced in a fresh watcher root.
# $0 must not be the watcher's path, or sourcing it runs its main loop.
run() { # case-name, login(0/1), snippet
  export FACTORY_WATCH_ROOT="$work/$1"
  export GH_LOG="$work/$1.gh.log"
  mkdir -p "$FACTORY_WATCH_ROOT/state"
  : > "$GH_LOG"
  FAKE_LOGIN=$2 GH_TOKEN=ghs_bot bash -c '
    # shellcheck disable=SC1090
    source "$1"
    '"$3" cr-login-check "$script" 2> "$work/$1.err"
}

posts() { grep -c ' pr comment ' "$1" || true; }

tname="no login: a trigger is skipped with 2 and nothing is posted"
out=$(run nologin 0 '
  rc=0; comment_pr acme/software-factory 7 "@coderabbitai resume" "" || rc=$?; echo "rc1=$rc"
  rc=0; comment_pr acme/software-factory 7 "@coderabbitai resume" "" || rc=$?; echo "rc2=$rc"
  rc=0; comment_pr acme/software-factory 7 "@coderabbitai review" "" || rc=$?; echo "rc3=$rc"')
[[ $out == *"rc1=2"* && $out == *"rc2=2"* && $out == *"rc3=2"* ]] || fail "expected rc 2 every time, got: $out"
[[ $(posts "$work/nologin.gh.log") == 0 ]] || fail "a trigger was posted without a personal login"
pass

tname="no login: recorded once per PR and command, then skipped quietly"
needs="$work/nologin/needs-scott.md"
[[ -f $needs ]] || fail "no needs-scott file written"
[[ $(grep -c '^## .* crtrigger-acme_software-factory-7-resume$' "$needs") == 1 ]] || fail "resume not recorded exactly once"
[[ $(grep -c '^## .* crtrigger-acme_software-factory-7-review$' "$needs") == 1 ]] || fail "review not recorded exactly once"
grep -q 'Post `@coderabbitai resume` on the PR by hand' "$needs" || fail "needs-scott entry does not name the command"
! grep -q 'already recorded' "$work/nologin.err" || fail "a repeat skip logged 'already recorded'"
! grep -q 'comment failed' "$work/nologin.err" || fail "a skip was logged as a failure"
[[ $(grep -c 'cr triggers off' "$work/nologin.err") == 1 ]] || fail "'cr triggers off' not logged exactly once per process"
pass

tname="no login: ordinary comments still post with the App token"
out=$(run plain 0 '
  rc=0; comment_pr acme/software-factory 7 "Factory note: hello" "" || rc=$?; echo "rc=$rc"')
[[ $out == *"rc=0"* ]] || fail "plain comment returned: $out"
grep -q '^GH_TOKEN=ghs_bot pr comment 7 -R acme/software-factory --body Factory note: hello$' "$work/plain.gh.log" \
  || fail "plain comment did not post with the App token: $(cat "$work/plain.gh.log")"
[[ ! -f $work/plain/needs-scott.md ]] || fail "a plain comment wrote needs-scott"
pass

tname="no login: the resume pair is skipped and writes no marker"
out=$(run pair 0 '
  rc=0; post_cr_resume_pair acme/software-factory 9 crresume-test || rc=$?; echo "rc=$rc"')
[[ $out == *"rc=2"* ]] || fail "resume pair returned: $out"
[[ ! -e $work/pair/state/crresume-test ]] || fail "resume pair wrote its marker"
[[ $(posts "$work/pair.gh.log") == 0 ]] || fail "resume pair posted"
pass

tname="no login: the resume pair records both resume and review in needs-scott"
needs="$work/pair/needs-scott.md"
[[ $(grep -c '^## .* crtrigger-acme_software-factory-9-resume$' "$needs") == 1 ]] || fail "pair did not record resume once"
[[ $(grep -c '^## .* crtrigger-acme_software-factory-9-review$' "$needs") == 1 ]] || fail "pair did not record review once"
pass

tname="no login: autopilot stop is skipped quietly with no marker"
out=$(run stop 0 '
  touch "$STATE/crautopilot-acme_software-factory-5"
  rc=0; comment_pr acme/software-factory 5 "@coderabbitai autopilot stop" crautostop-test || rc=$?; echo "rc=$rc"')
[[ $out == *"rc=2"* ]] || fail "autopilot stop returned: $out"
[[ ! -e $work/stop/state/crautostop-test ]] || fail "autopilot stop wrote its marker"
! grep -q 'autopilot stop failed' "$work/stop.err" || fail "skip logged as autopilot stop failed"
pass

tname="personal login: triggers post without the App token, as before"
out=$(run login 1 '
  rc=0; comment_pr acme/software-factory 7 "@coderabbitai review" "" || rc=$?; echo "rc=$rc"')
[[ $out == *"rc=0"* ]] || fail "trigger with a login returned: $out"
grep -q '^GH_TOKEN= pr comment 7 -R acme/software-factory --body @coderabbitai review$' "$work/login.gh.log" \
  || fail "trigger did not post with GH_TOKEN unset: $(cat "$work/login.gh.log")"
[[ ! -f $work/login/needs-scott.md ]] || fail "a posted trigger wrote needs-scott"
! grep -q 'cr triggers off' "$work/login.err" || fail "'cr triggers off' logged with a login"
pass
