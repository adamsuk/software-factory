#!/usr/bin/env bash
# Post-deploy check (#231): one request URL plus the response it should get.
#   check-post-deploy.sh URL EXPECTED_STATUS [BODY_SUBSTRING]
# Exit 0 when the response status equals EXPECTED_STATUS (and, when given, the
# body contains BODY_SUBSTRING). Exit 1 on a mismatch or an unreachable server,
# 2 on bad usage. Sends a plain GET with no headers or credentials of its own,
# and prints only the URL, the status and a verdict: never headers or the body.
set -euo pipefail

if (( $# < 2 || $# > 3 )); then
  echo "usage: check-post-deploy.sh URL EXPECTED_STATUS [BODY_SUBSTRING]" >&2
  exit 2
fi
url=$1 want=$2 needle=${3:-}
[[ $url =~ ^https?://[^[:space:]]+$ ]] || { echo "bad url (need http:// or https://)" >&2; exit 2; }
[[ $want =~ ^[1-5][0-9][0-9]$ ]] || { echo "bad expected status: $want" >&2; exit 2; }

body=$(mktemp)
trap 'rm -f "$body"' EXIT
rc=0
got=$(curl -sS -o "$body" -w '%{http_code}' --max-time "${POST_DEPLOY_TIMEOUT:-15}" \
  --proto '=http,https' "$url" 2>/dev/null) || rc=$?
if (( rc != 0 )); then
  echo "FAIL: ${url} unreachable (curl exit ${rc})"
  exit 1
fi
if [[ $got != "$want" ]]; then
  echo "FAIL: ${url} returned ${got}, expected ${want}"
  exit 1
fi
if [[ -n $needle ]] && ! grep -qF -- "$needle" "$body"; then
  echo "FAIL: ${url} returned ${got} but the body lacks the expected text"
  exit 1
fi
echo "ok: ${url} returned ${got} as expected"
