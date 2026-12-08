#!/usr/bin/env bash
# run_grok forwards GH_TOKEN only to the kinds whose prompts tell the agent to
# call gh, only when the App is configured and the token is a ghs_
# installation token (#210, #599). Offline: extracts the function from
# watch.sh and reads the prompt text the watcher writes.
set -euo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }
src=$root/scripts/watcher/watch.sh

fn=run_grok_gets_gh_token
awk -v f="$fn" '$0 ~ "^"f"\\(\\)" {p=1} p {print} p && /^\}/ {exit}' "$src" > "$work/fn.sh"
[[ -s $work/fn.sh ]] || fail "$fn not found in watch.sh"
# shellcheck disable=SC1091
source "$work/fn.sh"

# Placeholder values only: never a real token.
app=12345
inst=ghs_placeholderinstallationtoken
person=gho_placeholderpersonaltoken

gets() { FACTORY_GH_APP_ID=$1 GH_TOKEN=$2 "$fn" "$3"; }

# Acceptance: triage gets the token with the App and a ghs_ token.
gets "$app" "$inst" triage || fail "triage: no token with App and ghs_ token"
pass "triage gets GH_TOKEN when the App is configured and the token is ghs_"

# Acceptance: never without the App, never for a person's token.
! gets "" "$inst" triage || fail "triage: token forwarded without the App"
! gets "$app" "$person" triage || fail "triage: person's token forwarded"
! gets "$app" "" triage || fail "triage: empty token forwarded"
pass "triage gets no GH_TOKEN without the App or with a non-ghs_ token"

for k in foreman plan dependabot-triage; do
  gets "$app" "$inst" "$k" || fail "$k: no token with App and ghs_ token"
  ! gets "" "$inst" "$k" || fail "$k: token forwarded without the App"
  ! gets "$app" "$person" "$k" || fail "$k: person's token forwarded"
done
pass "foreman, plan and dependabot-triage follow the same rule"

for k in review fix conflict; do
  ! gets "$app" "$inst" "$k" || fail "$k: token forwarded"
done
pass "review, fix and conflict never get GH_TOKEN"

# run_grok decides with the function, not a copy of the rule.
# shellcheck disable=SC2016 # literal source text, not an expansion
grep -F -q '! run_grok_gets_gh_token "$kind" || grok_gh_token=1' "$src" || fail "run_grok does not use $fn"
pass "run_grok uses $fn"

# Audit: every run_grok kind whose prompt tells the agent to call gh is in the
# forwarded set. Prompts are written as printf lines after
# prompt="${STATE}/prompt-<name>-...", and run with run_grok <kind>. A line
# that forbids gh ("Do not run gh", "or run gh") is not an instruction to call it.
# shellcheck disable=SC2016 # awk program, not a shell expansion
awk '
  match($0, /prompt="\$\{STATE\}\/prompt-[a-z-]+-/) {
    name = substr($0, RSTART + 24, RLENGTH - 24)
    sub(/-$/, "", name)
    next
  }
  name != "" && /printf/ && /(^|[^a-z_-])gh([ ,.]|$)/ && !/(not|or) run gh/ { uses[name] = 1 }
  name != "" && match($0, /run_grok [a-z-]+ /) {
    kind = substr($0, RSTART + 9, RLENGTH - 10)
    if (uses[name]) print kind
    delete uses[name]
    name = ""
  }
' "$src" | sort -u > "$work/kinds"
[[ -s $work/kinds ]] || fail "audit found no prompt that calls gh (parser broken?)"
grep -qx triage "$work/kinds" || fail "audit did not see the triage prompt call gh (parser broken?)"
while read -r k; do
  gets "$app" "$inst" "$k" || fail "kind $k: prompt tells the agent to call gh, but GH_TOKEN is not forwarded"
done < "$work/kinds"
pass "every kind whose prompt calls gh gets GH_TOKEN: $(paste -sd' ' "$work/kinds")"

pass "all watch gh token tests passed"
