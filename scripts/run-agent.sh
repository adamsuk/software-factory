#!/usr/bin/env bash
# One entry point for an agent call (#633, part of #523). Callers name a
# provider; this script runs adapters/<provider>/run.sh and passes every other
# argument through unchanged, so callers need not know how each provider starts.
#
#   scripts/run-agent.sh [--provider <p>] --role <role> --prompt <file> [adapter args...]
#
# The provider is --provider, else FACTORY_PROVIDER, else grok. Known providers:
# grok, claudecode, opencode, stub. The adapter keeps its own safety checks (a
# model CLI refuses to start outside the station container, exit 9).
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

die() { echo "run-agent: $2" >&2; exit "$1"; }

provider="${FACTORY_PROVIDER:-grok}"
args=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --provider)
      [[ $# -ge 2 ]] || die 2 "missing value for --provider"
      provider="$2"; shift 2 ;;
    *) args+=("$1"); shift ;;
  esac
done

case "$provider" in
  grok|claudecode|opencode|stub) ;;
  *) die 2 "unknown provider '$provider' (expected grok, claudecode, opencode or stub)" ;;
esac

adapter="$here/adapters/$provider/run.sh"
[[ -f "$adapter" ]] || die 2 "no adapter for provider '$provider': $adapter"

exec bash "$adapter" ${args[@]+"${args[@]}"}
