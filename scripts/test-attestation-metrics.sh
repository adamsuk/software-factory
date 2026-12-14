#!/usr/bin/env bash
# Behaviour tests for scripts/attestation-metrics.sh. A fake gh serves
# fixtures and records every call, so the test proves the script only reads.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/attestation-metrics.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

export MOCK_GH="$work"

fail() { echo "FAIL: $*" >&2; exit 1; }

# gh is an exported function, so the test also works where $TMPDIR is noexec.
gh() {
  printf '%s\n' "$*" >> "$MOCK_GH/calls"
  case "$1 $2" in
    "release list") printf 'v3\nv2\nv1\n' ;;
    "release view")
      case "$3" in v1) echo 0 ;; *) echo 1 ;; esac ;;
    "release download")
      echo "$3" > "$MOCK_GH/cur"
      local dir=
      while [[ $# -gt 0 ]]; do [[ $1 == --dir ]] && dir=$2; shift; done
      echo data > "$dir/asset.bin" ;;
    "attestation verify")
      [[ "$(cat "$MOCK_GH/cur")" == v2 ]] && return 1
      return 0 ;;
    *) return 99 ;;
  esac
}
export -f gh

out=$(bash "$script" --repo acme/rel --limit 3) || fail "exit non-zero"
expected=$'v3 verified\nv2 unverified\nv1 no-assets\nverified 1/3'
[[ "$out" == "$expected" ]] || fail "unexpected output: $out"
echo "ok: verified, unverified, no-assets and summary"

if grep -Eq 'release (create|edit|delete|upload)|api .*(-X|--method)|issue |pr ' "$work/calls"; then
  fail "write call seen"
fi
echo "ok: read-only"

set +e
bash "$script" >/dev/null 2>"$work/err"
rc=$?
set -e
[[ $rc -ne 0 ]] || fail "missing --repo should fail"
grep -q Usage "$work/err" || fail "no usage text"
echo "ok: missing --repo prints usage and fails"
