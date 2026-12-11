#!/usr/bin/env bash
# Read-only share of releases with a verified attestation (station 06 metric).
#
# Usage: scripts/attestation-metrics.sh --repo <owner/name> [--limit N]
#
# For each of the last N published (non-draft) releases (default 10) it
# downloads the release assets into a temporary directory and runs
# `gh attestation verify` on each. Prints one line per release:
#   <tag> verified|unverified|no-assets
# then a summary line such as `verified 1/3`. The share counts every release
# listed, so a release with no assets counts against it.
# Exit 0: report printed. Exit 2: usage error. Exit 7: a gh read failed.
# The only gh calls are `release list`, `release view`, `release download`
# and `attestation verify`; none writes to GitHub.
set -euo pipefail

usage() {
  echo "Usage: $0 --repo OWNER/REPO [--limit N]" >&2
  exit 2
}

repo=
limit=10
while [[ $# -gt 0 ]]; do
  case $1 in
    --repo) [[ $# -ge 2 ]] || usage; repo=$2; shift 2 ;;
    --limit) [[ $# -ge 2 ]] || usage; limit=$2; shift 2 ;;
    *) usage ;;
  esac
done
[[ "$repo" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]] || usage
[[ "$limit" =~ ^[1-9][0-9]*$ ]] || usage

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tags=$(gh release list --repo "$repo" --limit "$limit" --json tagName,isDraft \
  --jq '.[] | select(.isDraft | not) | .tagName') || exit 7

total=0
ok=0
while IFS= read -r tag; do
  [[ -n "$tag" ]] || continue
  total=$((total + 1))
  count=$(gh release view "$tag" --repo "$repo" --json assets --jq '.assets | length') || exit 7
  if [[ "$count" == 0 ]]; then
    echo "$tag no-assets"
    continue
  fi
  dir=$(mktemp -d -p "$work")
  gh release download "$tag" --repo "$repo" --dir "$dir" >/dev/null 2>&1 || exit 7
  state=verified
  shopt -s nullglob
  files=("$dir"/*)
  shopt -u nullglob
  [[ ${#files[@]} -gt 0 ]] || state=no-assets
  for f in "${files[@]}"; do
    if ! gh attestation verify "$f" --repo "$repo" >/dev/null 2>&1; then
      state=unverified
      break
    fi
  done
  [[ "$state" == verified ]] && ok=$((ok + 1))
  echo "$tag $state"
done <<< "$tags"

echo "verified $ok/$total"
