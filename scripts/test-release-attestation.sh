#!/usr/bin/env bash
# Offline test (#654): .github/workflows/release.yml must attest the source
# archive with no continue-on-error, and a verify step must gate the upload.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root_dir=$(cd "$here/.." && pwd)
wf="${RELEASE_WORKFLOW:-$root_dir/.github/workflows/release.yml}"

fail() { echo "FAIL: $*" >&2; exit 1; }
[ -f "$wf" ] || fail "no workflow at $wf"

# Split the steps: one block per "      - " list item.
steps=$(awk '/^      - /{n++} n{print n "\t" $0}' "$wf")
step_of() { printf '%s\n' "$steps" | awk -F'\t' -v n="$1" '$1==n{print $2}'; }
find_step() { # grep pattern -> step number of first match
  printf '%s\n' "$steps" | grep -E -m1 -- "$1" | cut -f1 || true
}

attest=$(find_step 'uses: actions/attest-build-provenance@[0-9a-f]{40}')
[ -n "$attest" ] || fail "no attest-build-provenance step pinned by full commit SHA"
step_of "$attest" | grep -q 'continue-on-error' && fail "attest step has continue-on-error"

verify=$(find_step 'gh attestation verify')
[ -n "$verify" ] || fail "no gh attestation verify step"
step_of "$verify" | grep -q 'continue-on-error' && fail "verify step has continue-on-error"

upload=$(find_step 'gh release upload')
[ -n "$upload" ] || fail "no release upload step"
[ "$attest" -lt "$verify" ] || fail "verify must run after attest"
[ "$verify" -lt "$upload" ] || fail "verify must run before the release upload"

grep -q 'continue-on-error' "$wf" && fail "continue-on-error appears in $wf"
for p in id-token attestations contents; do
  grep -Eq "^[[:space:]]+$p: (write|read)" "$wf" || fail "permission $p missing"
done
echo "ok: release workflow attests and gates the upload on verify"
