#!/usr/bin/env bash
# Read-only PR status from the gate's view: required-checks state on the
# head commit, the latest review per reviewer on that same head commit, and
# the unresolved review-thread count, with a derived verdict. Never
# comments, labels, merges or pushes.
#
# Usage: scripts/pr-status.sh [owner/repo ...]
#
# With no arguments, reads FACTORY_REPOS (space-separated owner/repo), which
# defaults to FACTORY_HOME_REPO (the env value, then GITHUB_REPOSITORY, then
# this checkout's origin remote, then gh repo view). Any repo works,
# factory-authored or not (e.g. a Dependabot pull request): a repo with no
# readable `.github/factory.yml`, or none with a `required_checks` list,
# falls back to judging every reported check (the only option without a
# declared required list), the same as before this script knew about
# required checks.
#
# One line per open pull request, in number order within each repo, in the
# order repos were given (or the default order above):
#
#   <repo>#<number> author=<login> head=<short sha> \
#     checks=<green|pending|none|failing(name,name,...)> \
#     reviews=<login:STATE,...|-> threads=<n> \
#     [waiting=<hours>] \
#     verdict=<failing-ci|open-threads|changes-requested|pending|needs-review|ready|waiting-human> \
#     tier=<low|medium|high>
#
# checks is classified from `gh pr checks` against the pull request base
# branch's `required_checks` list in `.github/factory.yml` (read the same
# way scripts/gate-issue.sh reads it: the contents API with the raw media
# type, falling back to decoding base64 when it isn't honoured, then a
# top-level `required_checks` list). Optional checks (not in that list) are
# ignored entirely, even when failing. A required name with no matching
# check run is pending, same as one still running; pending always wins over
# a failing required check, the same rule scripts/gate-issue.sh uses for its
# own required checks. An empty check list, or no required_checks list at
# all (a confirmed-missing factory.yml, an unparseable required_checks
# value, or the key absent), is `none` and judges every reported check
# instead, so a plain repo still gets a status line. A failed read that
# is *not* a confirmed-missing file (a network or API error, say) is
# treated as unknown rather than `none`: it reports pending instead of
# falling back to judging every reported check, since a required check
# this script failed to read about is not the same as a repo that
# declares none. reviews and threads come from one or more `gh api graphql` calls per
# pull request, paginated to completion with their own cursors: reviews is
# the latest review (by submittedAt) per author login, kept only when that
# review's commit is the pull request's current head (an older commit's
# review never counts, including an approval); threads is the count of
# unresolved review threads on the whole pull request
# (GraphQL reviewThreads.isResolved), not filtered by commit, since a thread
# stays open until someone resolves it regardless of which commit raised it.
#
# Verdict precedence, highest first: failing-ci (a required check failed),
# open-threads (one or more unresolved review threads, regardless of any
# approval), changes-requested (the latest review on the head commit, from
# any reviewer, is CHANGES_REQUESTED), pending (required checks still
# running, missing, or none have reported), needs-review (required checks
# green, zero unresolved threads, but no reviewer's latest review on the
# head commit is APPROVED — including no review at all, and a COMMENTED-only
# review, since a comment never establishes that its feedback was addressed),
# ready (required checks green, zero unresolved threads, and at least one
# reviewer's latest review on the head commit is APPROVED, with none of them
# CHANGES_REQUESTED as their latest). A pull request is ready only with all
# of that; one reviewer's approval never overrides another reviewer's open
# thread or a different reviewer's change request, because threads and
# per-reviewer state are both counted independently.
#
# Review wait is a separate read and a separate function, so it can merge
# beside other status changes. For an open, non-draft pull request whose
# checks are green and that has no human review or issue comment yet, the
# line also prints waiting=<hours> (hours since the pull request was opened,
# half up to one decimal place). The clock is the current UTC time, or
# FACTORY_REVIEW_WAIT_NOW when that is a UTC instant. When that unrounded
# wait is strictly over the threshold, the verdict is waiting-human instead,
# including when a bot review would otherwise have made it ready,
# changes-requested, or open-threads. Exactly the threshold is not over.
# The threshold is FACTORY_REVIEW_WAIT_HOURS when that is a non-negative
# number of hours, and 24 otherwise. A draft, or a pull request whose checks
# are not green, is not flagged: no waiting= field, and the verdict above is
# unchanged. Bot-only activity is still waiting. A user is a bot by the same
# rule as scripts/factory-pr-metrics.sh (scripts/author_is_bot.py): GitHub
# marks them as a bot, the login ends with [bot], or the login is one of
# coderabbitai, dependabot, github-actions, and software-factory-line
# (case-insensitive, with or without a [bot] suffix). CodeRabbit,
# github-actions, dependabot, and software-factory-line do not count as a
# human look.
#
# Stale flag: an open pull request (draft or not) whose latest activity,
# the later of its head commit's committedDate and its most recent review's
# submittedAt, is strictly more than 7 days before the clock above prints
# stale=<whole days idle> before verdict=. Exactly 7 days is not stale. The
# verdict is unchanged: stale is a hygiene flag. When the commit date can't
# be read, nothing is printed (unknown is never stale).
#
# tier is advisory ordering only. It never merges, never labels
# factory:merge, and never skips review. A person still approves every
# pull request. The tier is computed from the factory's own checkout of
# the default branch, not from files in the pull request: scripts/risk-tier.sh
# beside this script classifies the changed paths, and that copy is the
# one in this checkout. The pull request only supplies the path list.
# agents.merge is not read or changed. Changed paths come from the compare
# API (repos/{repo}/compare/{base}...{head}), which includes a rename's
# previous name; both names are passed to the classifier. GitHub returns
# at most 300 files there, so a list of 300, or a missing files array, is
# high: a path past the cap must not lower the tier. When the pull request
# payload has no base ref, the paginated pulls files API is the fallback.
# It has the same previous-name field. GitHub returns at most 3000 files
# there, even with pagination, so a list of 3000 is high: count file
# records before expanding rename names, and keep a smaller complete list
# eligible for normal classification. An empty file list is medium.
# Both the compare and pulls filters emit jq @tsv; tab, newline, carriage
# return and backslash escapes are decoded before a path is classified.
#
# Exit 2: a repo argument is not owner/name shaped, or
# FACTORY_REVIEW_WAIT_HOURS or FACTORY_REVIEW_WAIT_NOW is set and invalid.
# No gh call, no stdout.
# Exit 7: a gh read failed, or returned something other than the expected
# JSON. Lines for pull requests already processed may already be on stdout.
# The only gh calls are read-only: `gh pr list`, `gh pr checks`,
# `gh api -H ... contents/.github/factory.yml` (best-effort, it never exits
# 7: a confirmed-missing file falls back to judging every check, any other
# failed read reports pending instead), `gh api graphql` (reviews,
# reviewThreads, and the separate review-wait query for isDraft, createdAt,
# review authors, and issue comments), and one changed-file read per pull
# request (`gh api repos/.../compare/...` or, with no base ref,
# `gh api --paginate repos/.../pulls/.../files`). A failed changed-file
# read exits 7. It never labels factory:merge.
set -euo pipefail

export LC_ALL=C

die() { echo "pr-status: $2" >&2; exit "$1"; }

# FACTORY_HOME_REPO: the env value, then GITHUB_REPOSITORY, then the origin
# remote of this checkout, then gh repo view. Prints nothing when none resolves.
factory_home_repo() {
  local r="${FACTORY_HOME_REPO:-${GITHUB_REPOSITORY:-}}" top url
  if [[ -z "$r" ]] && top=$(git rev-parse --show-toplevel 2>/dev/null) \
    && url=$(git -C "$top" remote get-url origin 2>/dev/null); then
    r=$(printf '%s\n' "$url" | sed -nE 's#\.git/?$##; s#^.*[:/]([^/:]+/[^/:]+)/?$#\1#p')
  fi
  if [[ -z "$r" ]]; then
    r=$(gh repo view --json nameWithOwner --jq .nameWithOwner 2>/dev/null) || r=""
  fi
  printf '%s\n' "$r"
}

if [[ $# -eq 0 ]]; then
  default_repos="${FACTORY_REPOS:-$(factory_home_repo)}"
  [[ -n "$default_repos" ]] || die 2 "no repos: pass owner/repo, or set FACTORY_REPOS or FACTORY_HOME_REPO"
  read -r -a repos <<< "$default_repos"
else
  repos=("$@")
fi

repo_re='^[A-Za-z0-9._-]+/[A-Za-z0-9._-]+$'
for r in "${repos[@]}"; do
  [[ "$r" =~ $repo_re ]] || die 2 "bad repo: $r"
done

# A large enough --limit that `gh pr list` (which already pages internally
# through as many GraphQL requests as it takes to reach this many results)
# returns every open pull request a factory repo actually has in one call,
# instead of silently stopping at some arbitrary small page size.
pr_list_limit=1000

# shellcheck disable=SC2016
review_query='query($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviews(first: 100) {
        pageInfo { hasNextPage endCursor }
        nodes { state submittedAt author { login } commit { oid } }
      }
      reviewThreads(first: 100) {
        pageInfo { hasNextPage endCursor }
        nodes { isResolved }
      }
    }
  }
}'

# shellcheck disable=SC2016
reviews_page_query='query($owner: String!, $name: String!, $number: Int!, $cursor: String!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviews(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { state submittedAt author { login } commit { oid } }
      }
    }
  }
}'

# shellcheck disable=SC2016
threads_page_query='query($owner: String!, $name: String!, $number: Int!, $cursor: String!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviewThreads(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { isResolved }
      }
    }
  }
}'

# Review-wait read, separate from the verdict query above so the two can
# merge apart. isDraft and createdAt decide whether the line is flagged.
# Review and issue-comment authors are classified with scripts/author_is_bot.py.
# shellcheck disable=SC2016
review_wait_query='query reviewWait($owner: String!, $name: String!, $number: Int!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      isDraft
      createdAt
      commits(last: 1) { nodes { commit { committedDate } } }
      lastReview: reviews(last: 1) { nodes { submittedAt } }
      reviews(first: 100) {
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename } }
      }
      comments(first: 100) {
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename } }
      }
    }
  }
}'

# shellcheck disable=SC2016
review_wait_reviews_page_query='query reviewWaitReviews($owner: String!, $name: String!, $number: Int!, $cursor: String!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      reviews(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename } }
      }
    }
  }
}'

# shellcheck disable=SC2016
review_wait_comments_page_query='query reviewWaitComments($owner: String!, $name: String!, $number: Int!, $cursor: String!) {
  repository(owner: $owner, name: $name) {
    pullRequest(number: $number) {
      comments(first: 100, after: $cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { author { login __typename } }
      }
    }
  }
}'

# hasNextPage (1/0) and endCursor, tab-separated, for one connection
# ("reviews" or "reviewThreads") inside a one-page GraphQL response file.
conn_page_info() {
  python3 -c '
import json, sys
with open(sys.argv[1], encoding="utf-8") as fh:
    data = json.load(fh)
info = data["data"]["repository"]["pullRequest"][sys.argv[2]]["pageInfo"]
print(("1" if info.get("hasNextPage") else "0") + "\t" + (info.get("endCursor") or ""))
' "$1" "$2"
}

# Required check names for one repo+ref, read the same way
# scripts/gate-issue.sh reads them (contents API, raw media type, base64
# fallback, top-level required_checks list), with PyYAML when it's
# importable. Unlike gate-issue.sh, which gates a merge and so must fail
# loudly, this is a best-effort status read: a confirmed-missing file (the
# contents API's own 404) prints nothing, which the caller treats as "no
# declared list, judge every reported check" -- that's the only case where
# falling back to the reported checks is safe, since the repo plainly has no
# required_checks to miss. Any other failed read (network error, a non-404
# API error, an unparseable response) returns 2 instead: the required set is
# merely unknown, not confirmed absent, so the caller must not let that be
# mistaken for "nothing required" and must never call the pull request ready
# on the strength of reported checks alone. Bad YAML or a required_checks
# value that isn't a list of strings prints nothing with exit 0, same as
# before: the file was read fine, it just doesn't declare a usable list.
# When PyYAML itself isn't importable (a documented gap on some hosts, see
# .github/factory.yml's required_checks comment), fall back to a minimal
# parser for the one shape this key actually takes: a top-level
# `required_checks:` block or flow list of plain strings.
fetch_required_checks() {
  local repo=$1 ref=$2 ref_q raw err_file api_status
  ref_q=$(python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$ref") \
    || return 2
  err_file=$(mktemp) || return 2
  api_status=0
  raw=$(gh api -H "Accept: application/vnd.github.raw" \
    "repos/${repo}/contents/.github/factory.yml?ref=${ref_q}" 2> "$err_file") || api_status=$?
  if [[ "$api_status" -ne 0 ]]; then
    if grep -q 'Not Found' "$err_file" 2> /dev/null \
      || printf '%s' "$raw" | python3 -c 'import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sys.exit(0 if isinstance(d, dict) and d.get("message") == "Not Found" else 1)' \
      > /dev/null 2>&1; then
      rm -f "$err_file"
      return 0
    fi
    rm -f "$err_file"
    return 2
  fi
  rm -f "$err_file"
  if printf '%s' "$raw" | python3 -c 'import json, sys
try:
    d = json.load(sys.stdin)
except Exception:
    sys.exit(1)
sys.exit(0 if isinstance(d, dict) and d.get("encoding") == "base64"
          and isinstance(d.get("content"), str) else 1)' \
    > /dev/null 2>&1; then
    raw=$(printf '%s' "$raw" | python3 -c 'import json, sys
d = json.load(sys.stdin)
sys.stdout.write(d["content"])' 2> /dev/null | base64 -d 2> /dev/null) || return 0
  fi
  printf '%s' "$raw" | python3 -c '
import sys


def parse_simple(text):
    def strip_comment(s):
        out = []
        in_s = in_d = False
        for ch in s:
            if ch == "\x27" and not in_d:
                in_s = not in_s
            elif ch == "\"" and not in_s:
                in_d = not in_d
            elif ch == "#" and not in_s and not in_d:
                break
            out.append(ch)
        return "".join(out)

    def unquote(s):
        s = s.strip()
        if len(s) >= 2 and s[0] == s[-1] and s[0] in "\x27\"":
            return s[1:-1]
        return s

    lines = text.splitlines()
    for i, raw_line in enumerate(lines):
        stripped = strip_comment(raw_line).strip()
        if stripped == "required_checks:":
            items = []
            for later in lines[i + 1:]:
                content = strip_comment(later).strip()
                if not content:
                    continue
                if not content.startswith("- "):
                    break
                items.append(unquote(content[2:]))
            return items
        if stripped.startswith("required_checks:"):
            rest = stripped[len("required_checks:"):].strip()
            if rest.startswith("[") and rest.endswith("]"):
                inner = rest[1:-1].strip()
                return [] if not inner else [unquote(p) for p in inner.split(",")]
            return None
    return None


text = sys.stdin.read()
try:
    import yaml
except Exception:
    yaml = None

checks = None
if yaml is not None:
    try:
        data = yaml.safe_load(text)
    except Exception:
        data = None
    if isinstance(data, dict):
        candidate = data.get("required_checks")
        if isinstance(candidate, list):
            checks = candidate
else:
    checks = parse_simple(text)

if not isinstance(checks, list):
    sys.exit(0)
if not all(
    isinstance(item, str) and "\n" not in item and "\r" not in item
    for item in checks
):
    sys.exit(0)
for item in checks:
    print(item)
' 2> /dev/null || true
}

# Page info for one review-wait connection. Exit 2 when the payload is not
# a review-wait read (no boolean isDraft): the caller then paginates nothing.
# check is 1 on the first page and 0 on a follow-up page, which has no isDraft.
review_wait_page_info() {
  python3 -c '
import json, sys
path, key, check = sys.argv[1], sys.argv[2], sys.argv[3]
with open(path, encoding="utf-8") as handle:
    data = json.load(handle)
pr = (data.get("data") or {}).get("repository", {}).get("pullRequest")
if not isinstance(pr, dict):
    raise SystemExit(1)
if check == "1" and not isinstance(pr.get("isDraft"), bool):
    raise SystemExit(2)
conn = pr.get(key)
if not isinstance(conn, dict):
    raise SystemExit(1)
info = conn.get("pageInfo") or {}
flag = "1" if info.get("hasNextPage") else "0"
end = info.get("endCursor") or ""
sys.stdout.write(flag + "\t" + end)
' "$1" "$2" "$3"
}

# Follow one review-wait connection to the last page. Own function so the
# verdict query above can merge without this pagination.
review_wait_paginate() {
  local repo=$1 number=$2 idx=$3 first=$4 key=$5 query=$6
  local owner=${repo%%/*} name=${repo##*/}
  local info="" rc=0 has="" cursor="" page=0 page_file="" prev_cursor=""
  info=$(review_wait_page_info "$first" "$key" 1) || rc=$?
  if [[ "$rc" -eq 2 ]]; then
    return 0
  fi
  if [[ "$rc" -ne 0 ]]; then
    die 7 "could not read review wait for $repo#$number"
  fi
  IFS=$'\t' read -r has cursor <<< "$info"
  while [[ "$has" == "1" ]]; do
    [[ -n "$cursor" ]] || die 7 "empty pagination cursor reading review wait for $repo#$number"
    page=$((page + 1))
    page_file="$tmp/${idx}.${number}.wait.${key}.${page}.json"
    if ! gh api graphql -f query="$query" \
      -F owner="$owner" -F name="$name" -F number="$number" \
      -f cursor="$cursor" > "$page_file" 2>/dev/null; then
      die 7 "could not read review wait for $repo#$number"
    fi
    prev_cursor=$cursor
    rc=0
    info=$(review_wait_page_info "$page_file" "$key" 0) || rc=$?
    if [[ "$rc" -ne 0 ]]; then
      die 7 "could not read review wait for $repo#$number"
    fi
    IFS=$'\t' read -r has cursor <<< "$info"
    if [[ "$has" == "1" && "$cursor" == "$prev_cursor" ]]; then
      die 7 "pagination cursor did not advance reading review wait for $repo#$number"
    fi
  done
}

# isDraft, createdAt, and the review and issue-comment authors used to decide
# waiting=. Writes $tmp/$idx.$number.wait.json. A payload without a boolean
# isDraft is not this read; pagination then does nothing and the line is not
# flagged. Kept apart from the verdict query so the two can merge apart.
fetch_review_wait() {
  local repo=$1 number=$2 idx=$3
  local owner=${repo%%/*} name=${repo##*/}
  local dest="$tmp/${idx}.${number}.wait.json"
  if ! gh api graphql -f query="$review_wait_query" \
    -F owner="$owner" -F name="$name" -F number="$number" \
    > "$dest" 2>/dev/null; then
    die 7 "could not read review wait for $repo#$number"
  fi
  review_wait_paginate "$repo" "$number" "$idx" "$dest" reviews "$review_wait_reviews_page_query"
  review_wait_paginate "$repo" "$number" "$idx" "$dest" comments "$review_wait_comments_page_query"
}

scripts_dir=${BASH_SOURCE[0]%/*}
case "$scripts_dir" in
  /*) ;;
  *) scripts_dir=$PWD/$scripts_dir ;;
esac

review_wait_hours=${FACTORY_REVIEW_WAIT_HOURS:-24}
if [[ ! "$review_wait_hours" =~ ^[0-9]+([.][0-9]+)?$ ]]; then
  die 2 "FACTORY_REVIEW_WAIT_HOURS must be a non-negative number of hours"
fi
review_wait_now=${FACTORY_REVIEW_WAIT_NOW:-}
if [[ -n "$review_wait_now" ]]; then
  python3 -c '
import sys
from datetime import datetime
raw = sys.argv[1]
text = raw[:-1] + "+00:00" if raw.endswith("Z") else raw
try:
    parsed = datetime.fromisoformat(text)
except ValueError:
    raise SystemExit(1)
if parsed.tzinfo is None:
    raise SystemExit(1)
' "$review_wait_now" || die 2 "FACTORY_REVIEW_WAIT_NOW must be a UTC instant"
fi

# --- risk tier --------------------------------------------------------------
# Own functions so this block can merge beside other edits to the pull
# request loop and the status-line classifier (#534, #557). The loop calls
# record_pr_tier once. emit_with_tiers appends tier= after the line is built.
# The classifier is scripts/risk-tier.sh beside this file, never a copy
# taken from the pull request.

risk_tier_sh=${BASH_SOURCE[0]%/*}/risk-tier.sh

# shellcheck disable=SC2016
compare_files_filter='
  if (.files | type) != "array" or (.files | length) >= 300 then
    "#TIER truncated"
  else
    .files[] | [.filename, (.previous_filename // "")] | @tsv
  end
'

# shellcheck disable=SC2016
pull_files_filter='.[] | [.filename, (.previous_filename // "")] | @tsv'

# GitHub's pulls-files endpoint, including pagination, stops at 3000 files.
PULL_FILES_CAP=3000

# Decode a jq @tsv file (filename, previous filename) to NUL-delimited
# paths. Backslash, tab, newline and CR escapes become the real characters.
# Both names are emitted for a rename. One process covers the whole list.
tsv_to_nul() {
  python3 -c 'import sys
def untsv(s):
    out = []
    i = 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s) and s[i + 1] in "tnr\\":
            out.append({"t": "\t", "n": "\n", "r": "\r", "\\": "\\"}[s[i + 1]])
            i += 2
        else:
            out.append(s[i])
            i += 1
    return "".join(out)
src, dest = sys.argv[1], sys.argv[2]
with open(src, "r", encoding="utf-8", newline="") as inf, open(dest, "wb") as outf:
    for raw in inf:
        line = raw.rstrip("\n").rstrip("\r")
        parts = line.split("\t")
        name = untsv(parts[0] if parts else "")
        prev = untsv(parts[1] if len(parts) > 1 else "")
        if name:
            outf.write(name.encode("utf-8") + b"\0")
        if prev and prev != name:
            outf.write(prev.encode("utf-8") + b"\0")
' "$1" "$2"
}

url_encode() {
  python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1], safe=""))' "$1"
}

# Compare file list as TSV (filename, previous filename). A truncated list
# is the single line "#TIER truncated".
fetch_compare_files() {
  local repo=$1 base=$2 head=$3 base_q head_q
  base_q=$(url_encode "$base") || return 1
  head_q=$(url_encode "$head") || return 1
  gh api "repos/${repo}/compare/${base_q}...${head_q}" --jq "$compare_files_filter"
}

# Paginated pulls file list, same two columns, for a payload with no base ref.
fetch_pull_files() {
  local repo=$1 number=$2
  gh api --paginate "repos/${repo}/pulls/${number}/files" --jq "$pull_files_filter"
}

# Print low|medium|high for a TSV file of name and previous name. Both
# names are passed for a rename. Returns non-zero when the classifier
# does not print one tier word.
tier_from_tsv() {
  local file=$1 first nul tier records
  if [[ -s "$file" ]]; then
    IFS= read -r first < "$file" || true
    if [[ "$first" == "#TIER truncated" ]]; then
      printf 'high\n'
      return 0
    fi
    # Count file records before expanding rename names. A pulls-files
    # response at GitHub's cap may have omitted a high path.
    records=$(grep -c '^' "$file" || true)
    records=${records//[[:space:]]/}
    if [[ "$records" -ge "$PULL_FILES_CAP" ]]; then
      printf 'high\n'
      return 0
    fi
  fi
  nul=$(mktemp "${tmp}/tier-nul.XXXXXX") || return 1
  tsv_to_nul "$file" "$nul" || {
    rm -f "$nul"
    return 1
  }
  tier=$("$risk_tier_sh" < "$nul") || {
    rm -f "$nul"
    return 1
  }
  rm -f "$nul"
  case "$tier" in
    low|medium|high) printf '%s\n' "$tier" ;;
    *) return 1 ;;
  esac
}

# Cache the tier for one pull request under $tmp. Returns non-zero when
# the changed-file read fails.
record_pr_tier() {
  local repo=$1 number=$2 base=$3 head=$4
  local key dest tsv tier
  key=${repo//\//__}
  dest="$tmp/tier-${key}-${number}"
  tsv="$tmp/tier-src-${key}-${number}.tsv"
  if [[ -n "$base" && -n "$head" ]]; then
    fetch_compare_files "$repo" "$base" "$head" > "$tsv" || return 1
  else
    fetch_pull_files "$repo" "$number" > "$tsv" || return 1
  fi
  tier=$(tier_from_tsv "$tsv") || return 1
  printf '%s\n' "$tier" > "$dest"
}

# Append tier=<low|medium|high> to each status line. The tier files were
# written by record_pr_tier for the same repo and number.
emit_with_tiers() {
  local line ref repo number key tier_file tier
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -n "$line" ]] || continue
    ref=${line%% *}
    repo=${ref%%#*}
    number=${ref##*#}
    key=${repo//\//__}
    tier_file="$tmp/tier-${key}-${number}"
    [[ -f "$tier_file" ]] || die 7 "no risk tier for ${repo}#${number}"
    IFS= read -r tier < "$tier_file" || die 7 "no risk tier for ${repo}#${number}"
    case "$tier" in
      low|medium|high) ;;
      *) die 7 "bad risk tier for ${repo}#${number}" ;;
    esac
    printf '%s tier=%s\n' "$line" "$tier"
  done < "$1"
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

manifest="$tmp/manifest.txt"
: > "$manifest"

declare -A required_cache=()
declare -A required_unknown_cache=()

idx=0
for repo in "${repos[@]}"; do
  prs_file="$tmp/${idx}.prs.json"
  if ! gh pr list --repo "$repo" --state open --limit "$pr_list_limit" \
    --json number,author,headRefOid,baseRefName > "$prs_file" 2>/dev/null; then
    die 7 "could not list pull requests for $repo"
  fi

  rows=$(python3 -c 'import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
if not isinstance(data, list):
    sys.exit(1)
for pr in sorted(data, key=lambda p: p["number"]):
    author = (pr.get("author") or {}).get("login") or "(unknown)"
    head = pr.get("headRefOid") or ""
    base = pr.get("baseRefName") or ""
    print("\t".join([str(pr["number"]), head, author, base]))' "$prs_file") \
    || die 7 "could not read the pull request list for $repo"

  while IFS=$'\t' read -r number head author base; do
    [[ -n "$number" ]] || continue
    [[ -n "$head" ]] || die 7 "no head commit for $repo#$number"

    checks_file="$tmp/${idx}.${number}.checks.json"
    checks_status=0
    gh pr checks "$number" --repo "$repo" --json name,bucket \
      > "$checks_file" 2>/dev/null || checks_status=$?
    if [[ "$checks_status" -ne 0 && "$checks_status" -ne 1 && "$checks_status" -ne 8 ]]; then
      die 7 "could not read checks for $repo#$number"
    fi
    if ! python3 -c 'import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
sys.exit(0 if isinstance(data, list) else 1)' "$checks_file" 2> /dev/null; then
      die 7 "could not read checks for $repo#$number"
    fi

    cache_key="${repo}"$'\x1f'"${base}"
    if [[ -z "${required_cache[$cache_key]+x}" ]]; then
      required_rc=0
      required_cache[$cache_key]=$(fetch_required_checks "$repo" "$base") || required_rc=$?
      if [[ "$required_rc" -eq 2 ]]; then
        required_unknown_cache[$cache_key]=1
      fi
    fi
    printf '%s' "${required_cache[$cache_key]}" > "$tmp/${idx}.${number}.required.txt"
    if [[ -n "${required_unknown_cache[$cache_key]+x}" ]]; then
      printf 'unknown' > "$tmp/${idx}.${number}.required_status.txt"
    else
      printf 'known' > "$tmp/${idx}.${number}.required_status.txt"
    fi

    gql_file="$tmp/${idx}.${number}.gql.json"
    if ! gh api graphql -f query="$review_query" \
      -F owner="${repo%%/*}" -F name="${repo##*/}" -F number="$number" \
      > "$gql_file" 2>/dev/null; then
      die 7 "could not read reviews for $repo#$number"
    fi

    reviews_extra=""
    rpage=0
    IFS=$'\t' read -r has cursor < <(conn_page_info "$gql_file" reviews)
    while [[ "$has" == "1" ]]; do
      [[ -n "$cursor" ]] || die 7 "empty pagination cursor reading reviews for $repo#$number"
      rpage=$((rpage + 1))
      page_file="$tmp/${idx}.${number}.gql.reviews.${rpage}.json"
      if ! gh api graphql -f query="$reviews_page_query" \
        -F owner="${repo%%/*}" -F name="${repo##*/}" -F number="$number" \
        -f cursor="$cursor" > "$page_file" 2>/dev/null; then
        die 7 "could not read reviews for $repo#$number"
      fi
      reviews_extra+="${reviews_extra:+,}${page_file}"
      prev_cursor=$cursor
      IFS=$'\t' read -r has cursor < <(conn_page_info "$page_file" reviews)
      if [[ "$has" == "1" && "$cursor" == "$prev_cursor" ]]; then
        die 7 "pagination cursor did not advance reading reviews for $repo#$number"
      fi
    done

    threads_extra=""
    tpage=0
    IFS=$'\t' read -r has cursor < <(conn_page_info "$gql_file" reviewThreads)
    while [[ "$has" == "1" ]]; do
      [[ -n "$cursor" ]] || die 7 "empty pagination cursor reading review threads for $repo#$number"
      tpage=$((tpage + 1))
      page_file="$tmp/${idx}.${number}.gql.threads.${tpage}.json"
      if ! gh api graphql -f query="$threads_page_query" \
        -F owner="${repo%%/*}" -F name="${repo##*/}" -F number="$number" \
        -f cursor="$cursor" > "$page_file" 2>/dev/null; then
        die 7 "could not read review threads for $repo#$number"
      fi
      threads_extra+="${threads_extra:+,}${page_file}"
      prev_cursor=$cursor
      IFS=$'\t' read -r has cursor < <(conn_page_info "$page_file" reviewThreads)
      if [[ "$has" == "1" && "$cursor" == "$prev_cursor" ]]; then
        die 7 "pagination cursor did not advance reading review threads for $repo#$number"
      fi
    done

    fetch_review_wait "$repo" "$number" "$idx"
    record_pr_tier "$repo" "$number" "$base" "$head" \
      || die 7 "could not read changed files for $repo#$number"

    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
      "$repo" "$number" "$head" "$author" "$idx" \
      "${reviews_extra:--}" "${threads_extra:--}" >> "$manifest"
  done <<< "$rows"

  idx=$((idx + 1))
done

status_lines=$tmp/status-lines.txt
python3 - "$tmp" "$manifest" "$scripts_dir" "$review_wait_hours" "$review_wait_now" > "$status_lines" << 'PY' || exit 7
import json
import os
import re
import sys
from datetime import datetime, timezone
from decimal import Decimal, ROUND_HALF_UP

tmp, manifest_path, scripts_dir, threshold_hours, now_raw = sys.argv[1:6]
sys.path.insert(0, scripts_dir)
from author_is_bot import author_is_bot


def classify_all_checks(entries):
    if not entries:
        return "none", []
    if any(e.get("bucket") == "pending" for e in entries):
        return "pending", []
    bad = sorted(
        e.get("name", "")
        for e in entries
        if e.get("bucket") != "pass"
    )
    if bad:
        return "failing", bad
    return "green", []


def classify_required_checks(entries, required, required_known):
    if not required:
        if not required_known:
            # The required-check set could not be read for a reason other
            # than a confirmed-missing factory.yml (a network or API
            # failure, say). Falling back to judging only the reported
            # checks could call a pull request ready while an actual
            # required check that just failed to be read never shows up.
            # Unknown must never look like "nothing required".
            return "pending", []
        return classify_all_checks(entries)
    pending = False
    bad = []
    for name in required:
        matching = [e for e in entries if e.get("name") == name]
        if not matching or any(e.get("bucket") == "pending" for e in matching):
            pending = True
            continue
        if not all(e.get("bucket") == "pass" for e in matching):
            bad.append(name)
    if pending:
        return "pending", []
    if bad:
        return "failing", sorted(bad)
    return "green", []


def load_extra_nodes(paths, key):
    nodes = []
    for path in paths:
        with open(path, encoding="utf-8") as handle:
            data = json.load(handle)
        nodes.extend(data["data"]["repository"]["pullRequest"][key]["nodes"])
    return nodes


def reviews_and_threads(gql, head_sha, reviews_extra, threads_extra):
    pr = gql["data"]["repository"]["pullRequest"]
    review_nodes = list(pr["reviews"]["nodes"]) + load_extra_nodes(reviews_extra, "reviews")
    thread_nodes = list(pr["reviewThreads"]["nodes"]) + load_extra_nodes(threads_extra, "reviewThreads")

    latest = {}
    for node in review_nodes:
        author = node.get("author") or {}
        login = author.get("login")
        if not login:
            continue
        commit = node.get("commit") or {}
        if commit.get("oid") != head_sha:
            continue
        submitted = node.get("submittedAt") or ""
        prev = latest.get(login)
        if prev is None or submitted >= prev[0]:
            latest[login] = (submitted, node.get("state"))
    unresolved = sum(1 for n in thread_nodes if n.get("isResolved") is False)
    review_str = ",".join(
        f"{login}:{state}" for login, (_, state) in sorted(latest.items())
    )
    latest_states = [state for _, state in latest.values()]
    return (review_str or "-"), unresolved, latest_states


def verdict(checks_state, unresolved, latest_states):
    if checks_state == "failing":
        return "failing-ci"
    if unresolved > 0:
        return "open-threads"
    if "CHANGES_REQUESTED" in latest_states:
        return "changes-requested"
    if checks_state != "green":
        return "pending"
    if "APPROVED" not in latest_states:
        return "needs-review"
    return "ready"


INSTANT_RE = re.compile(
    r"^[0-9]{4}-[0-9]{2}-[0-9]{2}T"
    r"[0-9]{2}:[0-9]{2}:[0-9]{2}"
    r"(?:\.[0-9]+)?"
    r"(?:Z|[+-][0-9]{2}:[0-9]{2})$"
)


def parse_instant(value):
    if not isinstance(value, str) or INSTANT_RE.fullmatch(value) is None:
        return None
    text = value[:-1] + "+00:00" if value.endswith("Z") else value
    try:
        parsed = datetime.fromisoformat(text)
    except ValueError:
        return None
    if parsed.tzinfo is None:
        return None
    return parsed.astimezone(timezone.utc)


def seconds_between(start, end):
    delta = end - start
    micros = (
        delta.days * 86400 * 1_000_000
        + delta.seconds * 1_000_000
        + delta.microseconds
    )
    return Decimal(micros) / Decimal(1_000_000)


def format_hours_1dp(seconds):
    hours = seconds / Decimal(3600)
    rounded = hours.quantize(Decimal("0.1"), rounding=ROUND_HALF_UP)
    return f"{rounded:.1f}"


def connection_nodes(payload, key):
    pr = (payload.get("data") or {}).get("repository", {}).get("pullRequest") or {}
    conn = pr.get(key) or {}
    nodes = conn.get("nodes") or []
    if not isinstance(nodes, list):
        return []
    return [node for node in nodes if isinstance(node, dict)]


def load_review_wait(directory, idx, number):
    path = os.path.join(directory, f"{idx}.{number}.wait.json")
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
    pr = (data.get("data") or {}).get("repository", {}).get("pullRequest")
    if not isinstance(pr, dict) or not isinstance(pr.get("isDraft"), bool):
        return None
    reviews = connection_nodes(data, "reviews")
    comments = connection_nodes(data, "comments")
    for key, bucket in (("reviews", reviews), ("comments", comments)):
        page = 1
        while True:
            extra = os.path.join(directory, f"{idx}.{number}.wait.{key}.{page}.json")
            if not os.path.isfile(extra):
                break
            with open(extra, encoding="utf-8") as handle:
                extra_data = json.load(handle)
            bucket.extend(connection_nodes(extra_data, key))
            page += 1
    return pr, reviews, comments


def human_looked(reviews, comments):
    for node in reviews + comments:
        if not author_is_bot(node.get("author")):
            return True
    return False


def review_wait_annotation(pr, reviews, comments, checks_state, now, threshold):
    """Hours since open, and waiting-human when that wait is over the threshold.

    Separate from verdict() so other status edits can merge beside it.
    Bot-only reviews and issue comments are still waiting. Exactly the
    threshold is not over. Drafts and non-green checks are not flagged.
    """
    if checks_state != "green" or pr.get("isDraft") is not False:
        return None, None
    opened = parse_instant(pr.get("createdAt"))
    if opened is None or opened > now:
        return None, None
    if human_looked(reviews, comments):
        return None, None
    waited = seconds_between(opened, now)
    shown = format_hours_1dp(waited)
    if waited > threshold * Decimal(3600):
        return shown, "waiting-human"
    return shown, None


def review_wait_for(directory, idx, number, checks_state, now, threshold):
    loaded = load_review_wait(directory, idx, number)
    if loaded is None:
        return None, None
    pr, reviews, comments = loaded
    return review_wait_annotation(pr, reviews, comments, checks_state, now, threshold)


def stale_days(directory, idx, number, now):
    """Whole days idle when over 7 days since the last commit or review."""
    path = os.path.join(directory, f"{idx}.{number}.wait.json")
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as handle:
        data = json.load(handle)
    pr = (data.get("data") or {}).get("repository", {}).get("pullRequest")
    if not isinstance(pr, dict):
        return None
    stamps = []
    for node in connection_nodes(data, "commits"):
        stamps.append(parse_instant((node.get("commit") or {}).get("committedDate")))
    if not stamps or stamps[-1] is None:
        return None
    for node in connection_nodes(data, "lastReview"):
        stamps.append(parse_instant(node.get("submittedAt")))
    latest = max(s for s in stamps if s is not None)
    if latest > now:
        return None
    idle = seconds_between(latest, now)
    if idle > Decimal(7 * 86400):
        return int(idle // Decimal(86400))
    return None


def parse_clock(value):
    if not value:
        return datetime.now(timezone.utc)
    parsed = parse_instant(value)
    if parsed is None:
        raise SystemExit(7)
    return parsed


now = parse_clock(now_raw)
threshold = Decimal(threshold_hours)


with open(manifest_path, encoding="utf-8") as handle:
    rows = [line.rstrip("\n").split("\t") for line in handle if line.strip()]

for repo, number, head, author, idx, reviews_extra, threads_extra in rows:
    with open(f"{tmp}/{idx}.{number}.checks.json", encoding="utf-8") as handle:
        entries = json.load(handle)
    with open(f"{tmp}/{idx}.{number}.required.txt", encoding="utf-8") as handle:
        required = [line.strip() for line in handle if line.strip()]
    with open(f"{tmp}/{idx}.{number}.required_status.txt", encoding="utf-8") as handle:
        required_known = handle.read().strip() == "known"
    checks_state, bad_names = classify_required_checks(entries, required, required_known)

    with open(f"{tmp}/{idx}.{number}.gql.json", encoding="utf-8") as handle:
        gql = json.load(handle)
    reviews_extra_paths = [] if reviews_extra == "-" else reviews_extra.split(",")
    threads_extra_paths = [] if threads_extra == "-" else threads_extra.split(",")
    review_str, unresolved, latest_states = reviews_and_threads(
        gql, head, reviews_extra_paths, threads_extra_paths
    )

    if checks_state == "failing":
        checks_field = "failing(" + ",".join(bad_names) + ")"
    else:
        checks_field = checks_state

    verdict_text = verdict(checks_state, unresolved, latest_states)
    waiting_text, verdict_override = review_wait_for(
        tmp, idx, number, checks_state, now, threshold
    )
    if verdict_override:
        verdict_text = verdict_override
    waiting_field = ""
    if waiting_text is not None:
        waiting_field = f" waiting={waiting_text}"
    stale = stale_days(tmp, idx, number, now)
    stale_field = "" if stale is None else f" stale={stale}"
    line = (
        f"{repo}#{number} author={author} head={head[:7]} "
        f"checks={checks_field} reviews={review_str} threads={unresolved}"
        f"{waiting_field}{stale_field} verdict={verdict_text}"
    )
    print(line)
PY
emit_with_tiers "$status_lines"
