#!/usr/bin/env bash
# Offline test (#632): the station Containerfile's apt-get install step must
# list ripgrep, because opencode's grep and glob tools shell out to `rg`.
# The Containerfile is read as text; no Docker, no network.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root_dir=$(cd "$here/.." && pwd)
cf="${STATION_CONTAINERFILE:-$root_dir/containers/station/Containerfile}"

fail() { echo "FAIL: $*" >&2; exit 1; }

[ -f "$cf" ] || fail "no Containerfile at $cf"

# Join continuation lines, drop comments, keep the apt-get install step.
step=$(sed -e ':a' -e '/\\$/N; s/\\\n//; ta' "$cf" | grep -v '^[[:space:]]*#' \
  | grep -E 'apt-get install -y --no-install-recommends[[:space:]]+bash' || true)
[ -n "$step" ] || fail "apt-get install step (bash curl git jq ...) not found in $cf"

echo "$step" | grep -E -q '(^|[[:space:]])ripgrep([[:space:]]|$)' \
  || fail "ripgrep is not in the station apt-get install step"
echo "ok: station image installs ripgrep"
