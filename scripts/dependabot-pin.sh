#!/usr/bin/env bash
# Dependabot pinned-SHA fix (#692). Usage: dependabot-pin.sh <repo> <pr> <dir>
#
# Handles one narrow Dependabot failure: the PR's only failing required check
# fails because a test or baseline file pins the exact SHA the PR replaces.
# Only then, and only after the GitHub API confirms the PR's new SHA is the
# commit of the tag in the PR's version comment, it replaces that pin with the
# new SHA and commits the change in <dir> (the PR head checkout). It never
# pushes; the watcher pushes. It changes nothing but the pinned SHA text.
#
# Exit codes:
#   0  fixed: one commit made in <dir>, ready to push
#   3  not applicable: report to the maintainer as before (no change made)
#   4  tag and SHA do not match, or could not be verified (no change made)
#
# Uses gh (pr checks, pr diff, api) and git. Author name from
# FACTORY_PIN_AUTHOR (default software-factory-line[bot]).
set -uo pipefail

repo=${1:-}
pr=${2:-}
dir=${3:-}
[[ $repo =~ ^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$ && $pr =~ ^[0-9]+$ && -d $dir ]] || exit 3

say() { printf 'dependabot-pin: %s\n' "$*" >&2; }

# 1. Exactly one failing required check.
checks=$(timeout 90 gh pr checks "$pr" -R "$repo" --required 2>/dev/null || true)
nfail=$(awk -F'\t' '$2 == "fail"' <<<"$checks" | grep -c . || true)
if [[ $nfail != 1 ]]; then
  say "not applicable: ${nfail} failing required checks"
  exit 3
fi

# 2. One old SHA, one new SHA, one action and one version comment in the diff.
diff=$(timeout 90 gh pr diff "$pr" -R "$repo" 2>/dev/null || true)
re='uses:[[:space:]]*([A-Za-z0-9_.-]+/[A-Za-z0-9_./-]+)@([0-9a-f]{40})([[:space:]]*#[[:space:]]*([A-Za-z0-9._-]+))?'
old_shas=() new_shas=() actions=() tags=()
while IFS= read -r line; do
  [[ $line == ---* || $line == +++* ]] && continue
  if [[ $line =~ ^([-+])(.*)$ ]]; then
    sign=${BASH_REMATCH[1]}
    body=${BASH_REMATCH[2]}
    if [[ $body =~ $re ]]; then
      if [[ $sign == - ]]; then
        old_shas+=("${BASH_REMATCH[2]}")
      else
        new_shas+=("${BASH_REMATCH[2]}")
        actions+=("${BASH_REMATCH[1]}")
        tags+=("${BASH_REMATCH[4]:-}")
      fi
      continue
    fi
  fi
done <<<"$diff"
uniq1() { printf '%s\n' "$@" | sort -u | grep -c . || true; }
if [[ $(uniq1 "${old_shas[@]:-}") != 1 || $(uniq1 "${new_shas[@]:-}") != 1 \
  || $(uniq1 "${actions[@]:-}") != 1 || $(uniq1 "${tags[@]:-}") != 1 ]]; then
  say "not applicable: diff has no single action bump with a version comment"
  exit 3
fi
old=${old_shas[0]}
new=${new_shas[0]}
action=${actions[0]}
tag=${tags[0]}
if [[ -z $tag || $old == "$new" ]]; then
  say "not applicable: no version comment"
  exit 3
fi
IFS=/ read -r owner name _ <<<"$action"

# 3. The old SHA must still be pinned in test or baseline files, and only there.
mapfile -t files < <(git -C "$dir" grep -lIF -- "$old" 2>/dev/null || true)
if (( ${#files[@]} == 0 || ${#files[@]} > 5 )); then
  say "not applicable: old SHA pinned in ${#files[@]} files"
  exit 3
fi
test_re='(^|/)(tests?|baseline|fixtures)/|(^|/)test[-_][^/]*$|[-_.]tests?\.[^/]*$|\.spec\.'
for f in "${files[@]}"; do
  base=${f##*/}
  if [[ $f == .github/* || $f == AGENTS.md || $f == agents/* || $f == CODEOWNERS \
    || $f == scripts/watcher/* || $f == scripts/watcher-preflight.sh \
    || $f == scripts/build-station-image.sh || $f == containers/* \
    || $f == .coderabbit.yaml || $base == *.lock || $base == go.sum \
    || $base == package-lock.json || $base == pnpm-lock.yaml || $base == yarn.lock \
    || $base == Pipfile.lock || $base == Gemfile.lock || $base == composer.lock ]] \
    || ! [[ $f =~ $test_re ]]; then
    say "not applicable: old SHA pinned outside test or baseline files (${f})"
    exit 3
  fi
done

# 4. Confirm through the API that the new SHA is the commit of that tag.
[[ $tag =~ ^[A-Za-z0-9._-]+$ && $owner =~ ^[A-Za-z0-9._-]+$ && $name =~ ^[A-Za-z0-9._-]+$ ]] || exit 3
resolved=""
ref_json=$(timeout 60 gh api "repos/${owner}/${name}/git/ref/tags/${tag}" 2>/dev/null || true)
for _ in 1 2 3; do
  otype=$(jq -r '.object.type // ""' <<<"$ref_json" 2>/dev/null || true)
  osha=$(jq -r '.object.sha // ""' <<<"$ref_json" 2>/dev/null || true)
  [[ $osha =~ ^[0-9a-f]{40}$ ]] || break
  if [[ $otype == commit ]]; then resolved=$osha; break; fi
  [[ $otype == tag ]] || break
  ref_json=$(timeout 60 gh api "repos/${owner}/${name}/git/tags/${osha}" 2>/dev/null || true)
done
if [[ $resolved != "$new" ]]; then
  say "tag ${tag} of ${owner}/${name} is '${resolved:-unresolved}', not ${new}; not fixing"
  exit 4
fi

# 5. Replace the pin and nothing else.
for f in "${files[@]}"; do
  sed -i "s/${old}/${new}/g" "${dir}/${f}" || { git -C "$dir" checkout -- . ; exit 3; }
done
bad=$(git -C "$dir" diff --numstat | awk '$1 != $2 {print $3}')
if [[ -n $bad ]] || [[ $(git -C "$dir" diff --name-only | sort) != "$(printf '%s\n' "${files[@]}" | sort)" ]]; then
  git -C "$dir" checkout -- .
  say "not applicable: edit was not a pure pin swap"
  exit 3
fi
author=${FACTORY_PIN_AUTHOR:-software-factory-line[bot]}
git -C "$dir" add -- "${files[@]}"
if ! git -C "$dir" -c "user.name=${author}" -c "user.email=${author// /-}@users.noreply.github.com" \
  commit -q -m "Update pinned SHA to ${new:0:7} (${action} ${tag})" >&2; then
  git -C "$dir" reset -q --hard HEAD
  exit 3
fi
say "pinned ${old:0:7} -> ${new:0:7} (${action} ${tag}) in ${files[*]}"
exit 0
