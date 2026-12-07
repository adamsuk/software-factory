#!/usr/bin/env bash
# Path-based risk tier for one set of changed paths.
# Advisory ordering only. It never merges, never labels factory:merge, and never skips review.
# The tier is computed from the factory's own checkout of the default branch, not from files in the pull request.
# A person still approves every pull request. This script does not read or change agents.merge.
# The rules are this file, the copy that sits with the other factory scripts.
# The pull request only supplies changed paths on stdin. Nothing in the pull request is opened, executed, or trusted as the classifier.
#
# Reads NUL-delimited paths on stdin (the same shape as
# `git diff -z --name-only`). For a rename, pass both the old and the new
# name; this script has no rename metadata of its own. Prints exactly one
# of: low, medium, high. The highest tier across the paths wins. An empty
# list is medium: an unknown change is never low.
#
# high: any path scripts/protected-paths.sh would print; anything under
#   scripts/watcher/, containers/ or adapters/; any path that names secrets
#   or auth handling (secret_high, below). A `..` path segment is high, so
#   a relative path cannot hide a higher tier.
# low: every path is under metrics/, audits/, postmortems/ or docs/, or is
#   exactly CHANGELOG.md, and no path is under .github/ or agents/.
# medium: everything else.
#
# Exit 0 when a tier was printed. If the protected-path check cannot be
# run, the tier is high (still exit 0), so a broken check never looks low.
set -euo pipefail

export LC_ALL=C

script_dir=${BASH_SOURCE[0]%/*}
if [[ "$script_dir" == "${BASH_SOURCE[0]}" ]]; then
  script_dir=.
fi
protected_sh=$script_dir/protected-paths.sh

# secrets or auth handling, by path name only. "auth" is its own word, or
# the word "authentication", so a low path that merely says "author" stays
# low. token, secret, credential, password, passwd, oauth, api key and
# private key match inside a file name. Key and env material matches too.
# secret_high is matched against a lowercase copy of the path so an
# uppercase name such as docs/SECRETS.md is high; other rules still see
# the original path, and metrics/author-notes.md stays low.
secret_high='[Ss]ecret|[Cc]redential|[Pp]assword|[Pp]asswd|[Tt]oken|[Oo]auth|[Aa][Pp][Ii][-_]?[Kk]ey|[Pp]rivate[-_]?[Kk]ey|(^|[^A-Za-z])[Aa]uth(entication)?([^A-Za-z]|$)|(^|/)[^/]*\.(pem|key|p12|pfx)$|(^|/)\.env($|\.)|(^|/)(id_rsa|id_dsa|id_ecdsa|id_ed25519)([^/]*)$|(^|/)hosts\.yml$|(^|/)\.netrc$|(^|/)credentials\.json$|(^|/)(\.factory-secrets|secrets|\.secrets)(/|$)'
extra_high='^(scripts/watcher|containers|adapters)(/|$)'
low_tree='^(metrics|audits|postmortems|docs)/'
changelog='^CHANGELOG\.md$'
blocks_low='^(\.github|agents)(/|$)'

blob=$(mktemp)
trap 'rm -f "$blob"' EXIT
cat > "$blob"

if [[ ! -s "$blob" ]]; then
  printf 'medium\n'
  exit 0
fi

if [[ ! -x "$protected_sh" ]]; then
  printf 'high\n'
  exit 0
fi
protected_out=$("$protected_sh" < "$blob") || {
  printf 'high\n'
  exit 0
}
if [[ -n "$protected_out" ]]; then
  printf 'high\n'
  exit 0
fi

tier=low
while IFS= read -r -d '' path; do
  if [[ "$path" == ".." || "$path" == ../* || "$path" == */../* || "$path" == */.. ]]; then
    printf 'high\n'
    exit 0
  fi
  path_lc=${path,,}
  if [[ "$path" =~ $extra_high || "$path_lc" =~ $secret_high ]]; then
    printf 'high\n'
    exit 0
  fi
  if [[ ! "$path" =~ $blocks_low && ( "$path" =~ $low_tree || "$path" =~ $changelog ) ]]; then
    continue
  fi
  tier=medium
done < "$blob"

printf '%s\n' "$tier"
