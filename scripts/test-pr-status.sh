#!/usr/bin/env bash
# Behaviour tests for scripts/pr-status.sh. ShellCheck covers this file.
# A fake gh is the only gh on PATH, and HOME is private, so this suite never
# reads real credentials. The fake serves canned JSON per call and logs every
# call, so the tests can also prove the script only reads.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
script="$here/pr-status.sh"

fail() {
  printf 'FAIL (%s): %s\n' "$tname" "$*" >&2
  for f in "$stdout_file" "$stderr_file" "$log"; do
    if [[ -n "${f:-}" && -f "$f" ]]; then
      printf '%s\n' "--- $f ---" >&2
      cat "$f" >&2 || true
    fi
  done
  exit 1
}
pass() { echo "ok: $tname"; }

tname=startup
[[ -x "$script" ]] || fail "pr-status.sh is not executable"
read -r shebang < "$script"
[[ "$shebang" == "#!/usr/bin/env bash" ]] || fail "shebang is [$shebang]"

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT

# Found with the real HOME still in place, before it's replaced below: the
# fake HOME hides any PyYAML installed under the real one (user
# site-packages), so without this, fetch_required_checks always falls back
# to its minimal parser and the YAML-dict validation path it shares with
# gate-issue.sh never runs under test. PYTHONPATH carries no credentials, so
# restoring it doesn't weaken the HOME sandbox below.
PYYAML_DIR=$(python3 -c 'import yaml, os; print(os.path.dirname(os.path.dirname(yaml.__file__)))' 2>/dev/null || true)
if [[ -n "$PYYAML_DIR" ]]; then
  PYTHONPATH="$PYYAML_DIR${PYTHONPATH:+:$PYTHONPATH}"
  export PYTHONPATH
fi

# Required, not just preferred: pr-status.sh's minimal fallback parser (used
# when PyYAML isn't importable) reads an unquoted YAML scalar like `true` as
# the literal string "true", not a rejected non-string item, so the
# non-string-item test below would silently pass for the wrong reason
# without PyYAML actually backing the YAML-dict validation path.
tname=pyyaml-required
python3 -c 'import yaml' 2>/dev/null \
  || fail "PyYAML is required to run this suite (pip install -r requirements.txt)"

HOME=$(mktemp -d)
export HOME
bin=$root/bin
log=$root/gh.log
stdout_file=$root/stdout.txt
stderr_file=$root/stderr.txt
mkdir -p "$bin"

SHA=1a2b3c4d5e6f7890abcdef1234567890abcdef12

# The fake dispatches on the gh subcommand and records every call (joined by
# \x1f so a test can assert on exact arguments) to $GH_LOG. "pr checks" and
# "api graphql" fall back to an empty/default fixture when no per-call one
# was written, the same way "pr list" already did, so a test that only
# cares about one thing (e.g. the pull request list itself) doesn't have to
# wire up every downstream call too.
cat > "$bin/gh" << 'FAKE'
#!/usr/bin/env bash
set -euo pipefail
{
  printf '%s\x1f' "$@"
  printf '\n'
} >> "${GH_LOG:?}"
case "$1 $2" in
  "pr list")
    repo="" prev=""
    for arg in "$@"; do
      case "$prev" in --repo) repo=$arg ;; esac
      prev=$arg
    done
    file="${GH_DIR:?}/prs-${repo//\//_}.json"
    if [[ -f "$file" ]]; then cat "$file"; else echo "[]"; fi
    ;;
  "pr checks")
    num=$3
    repo="" prev=""
    for arg in "$@"; do
      case "$prev" in --repo) repo=$arg ;; esac
      prev=$arg
    done
    file="${GH_DIR:?}/checks-${repo//\//_}-${num}.json"
    rc_file="${GH_DIR:?}/checks-${repo//\//_}-${num}.rc"
    if [[ -f "$file" ]]; then cat "$file"; else echo "[]"; fi
    if [[ -f "$rc_file" ]]; then exit "$(cat "$rc_file")"; fi
    ;;
  "api -H")
    path=""
    for arg in "$@"; do
      case "$arg" in repos/*) path=$arg ;; esac
    done
    rest=${path#repos/}
    repopart=${rest%%/contents/*}
    refpart=${rest##*ref=}
    file="${GH_DIR:?}/factory-${repopart//\//_}-${refpart}.json"
    fail_file="${GH_DIR:?}/factory-${repopart//\//_}-${refpart}.fail"
    if [[ -f "$file" ]]; then
      cat "$file"
    elif [[ -f "$fail_file" ]]; then
      cat "$fail_file" >&2
      exit 1
    else
      echo "gh: Not Found (HTTP 404)" >&2
      exit 1
    fi
    ;;
  "api graphql")
    owner="" name="" number="" cursor="" op=gql
    for arg in "$@"; do
      case "$arg" in
        owner=*) owner=${arg#owner=} ;;
        name=*) name=${arg#name=} ;;
        number=*) number=${arg#number=} ;;
        cursor=*) cursor=${arg#cursor=} ;;
        *reviewWaitReviews*) op=wait-reviews ;;
        *reviewWaitComments*) op=wait-comments ;;
        *reviewWait*) op=wait ;;
      esac
    done
    if [[ -n "$cursor" ]]; then
      file="${GH_DIR:?}/${op}-${owner}_${name}-${number}-${cursor}.json"
    else
      file="${GH_DIR:?}/${op}-${owner}_${name}-${number}.json"
    fi
    if [[ -f "$file" ]]; then
      cat "$file"
    elif [[ "$op" == wait && -z "$cursor" && -f "${GH_DIR:?}/gql-${owner}_${name}-${number}.json" ]]; then
      # Older cases have no review-wait fixture. Serve the verdict payload;
      # it has no isDraft, so the script prints no waiting field.
      cat "${GH_DIR:?}/gql-${owner}_${name}-${number}.json"
    elif [[ "$op" == wait && -z "$cursor" && -f "${GH_DIR:?}/gql-default.json" ]]; then
      cat "${GH_DIR:?}/gql-default.json"
    elif [[ "$op" == gql && -z "$cursor" && -f "${GH_DIR:?}/gql-default.json" ]]; then
      cat "${GH_DIR:?}/gql-default.json"
    else
      exit 1
    fi
    ;;
  "api repos"*)
    case "$2" in
      */compare/*)
        rest=${2#repos/}
        repopart=${rest%%/compare/*}
        file="${GH_DIR:?}/compare-${repopart//\//_}.tsv"
        fail="${GH_DIR:?}/compare-${repopart//\//_}.fail"
        if [[ -f "$fail" ]]; then exit 1; fi
        if [[ -f "$file" ]]; then cat "$file"; fi
        ;;
      *)
        exit 99
        ;;
    esac
    ;;
  "api --paginate")
    path=""
    for arg in "$@"; do
      case "$arg" in
        repos/*/pulls/*/files) path=$arg ;;
      esac
    done
    rest=${path#repos/}
    repopart=${rest%%/pulls/*}
    num=${rest#*/pulls/}
    num=${num%%/*}
    file="${GH_DIR:?}/files-${repopart//\//_}-${num}.tsv"
    fail="${GH_DIR:?}/files-${repopart//\//_}-${num}.fail"
    if [[ -z "$path" || -f "$fail" ]]; then exit 1; fi
    if [[ -f "$file" ]]; then cat "$file"; fi
    ;;
  *)
    exit 99
    ;;
esac
FAKE
chmod +x "$bin/gh"

for tool in bash mktemp rm cat grep chmod seq base64 wc; do
  ln -s "$(command -v "$tool")" "$bin/$tool"
done
# Resolve through shims (asdf, pyenv) so the symlink still runs.
ln -s "$(python3 -c 'import sys; print(sys.executable)')" "$bin/python3"
# Absolute jq, captured before PATH is replaced: the compare filter is
# tested directly, and the fake gh never runs jq itself.
JQ=$(command -v jq)
COMPARE_FILTER=$(awk '
  $0 == "compare_files_filter='"'"'" { grab=1; next }
  grab && $0 == "'"'"'" { exit }
  grab { print }
' "$script")
PATH=$bin
export PATH
hash -r
export GH_LOG="$log" GH_DIR="$root"

# Existing whole-line assertions were written before the advisory tier
# field. They stay byte-for-byte. Drop a trailing tier= so those checks
# still see the pre-tier line. New tests call run_raw and assert tier=.
strip_tier_line() {
  local line=$1 tier suffix
  case "$line" in
    *' tier=low'|*' tier=medium'|*' tier=high')
      tier=${line##* tier=}
      suffix=" tier=${tier}"
      printf '%s\n' "${line%"$suffix"}"
      ;;
    *)
      printf '%s\n' "$line"
      ;;
  esac
}

run_script() {
  : > "$log"
  status=0
  "$script" "$@" > "$stdout_file.raw" 2> "$stderr_file" || status=$?
  : > "$stdout_file"
  if [[ -s "$stdout_file.raw" ]]; then
    while IFS= read -r line || [[ -n "$line" ]]; do
      strip_tier_line "$line"
    done < "$stdout_file.raw" > "$stdout_file"
  fi
}

run_raw() {
  : > "$log"
  status=0
  "$script" "$@" > "$stdout_file" 2> "$stderr_file" || status=$?
}

assert_status() { [[ "$status" -eq "$1" ]] || fail "expected exit $1, got $status"; }
assert_no_output() { [[ ! -s "$stdout_file" ]] || fail "stdout is not empty"; }

prs() { printf '%s' "$1" > "$root/prs-${2//\//_}.json"; }
checks() { printf '%s' "$1" > "$root/checks-${2//\//_}-${3}.json"; }
checks_rc() { printf '%s' "$1" > "$root/checks-${2//\//_}-${3}.rc"; }
gql() { printf '%s' "$1" > "$root/gql-${2}_${3}-${4}.json"; }
gql_page() { printf '%s' "$1" > "$root/gql-${2}_${3}-${4}-${5}.json"; }
factory_yml() { printf '%s' "$1" > "$root/factory-${2//\//_}-${3}.json"; }
# A failed factory.yml read that is not a confirmed 404: $1 is the stderr
# text the fake gh emits (anything other than containing "Not Found").
factory_yml_fail() { printf '%s' "$1" > "$root/factory-${2//\//_}-${3}.fail"; }
# Changed-file fixtures. compare is used when the pull request has a base
# ref; the pulls files list is the fallback when it does not. TSV is
# filename, then the previous filename (empty when the file was not renamed).
pr_files() { printf '%s\n' "$1" > "$root/files-${2//\//_}-${3}.tsv"; }
compare_tsv() { printf '%s\n' "$1" > "$root/compare-${2//\//_}.tsv"; }
compare_fail() { printf 'fail\n' > "$root/compare-${1//\//_}.fail"; }

thread() { printf '{"isResolved":%s}' "$1"; }
review() { printf '{"state":"%s","submittedAt":"%s","author":{"login":"%s"},"commit":{"oid":"%s"}}' "$2" "$3" "$1" "$4"; }

gql_body() {
  # gql_body <reviews-nodes> <threads-nodes> [reviews-hasNext 0/1] \
  #   [reviews-cursor] [threads-hasNext 0/1] [threads-cursor]
  local rhn="${3:-0}" rcur="${4:-}" thn="${5:-0}" tcur="${6:-}"
  local rhnj="false" thnj="false" rcj="null" tcj="null"
  [[ "$rhn" == 1 ]] && rhnj=true
  [[ "$thn" == 1 ]] && thnj=true
  [[ -n "$rcur" ]] && rcj="\"$rcur\""
  [[ -n "$tcur" ]] && tcj="\"$tcur\""
  printf '{"data":{"repository":{"pullRequest":{"reviews":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]},"reviewThreads":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]}}}}}' \
    "$rhnj" "$rcj" "$1" "$thnj" "$tcj" "$2"
}

reviews_page_body() {
  # reviews_page_body <nodes> <hasNext 0/1> <cursor-or-empty>
  local hnj="false" cj="null"
  [[ "$2" == 1 ]] && hnj=true
  [[ -n "$3" ]] && cj="\"$3\""
  printf '{"data":{"repository":{"pullRequest":{"reviews":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]}}}}}' "$hnj" "$cj" "$1"
}

threads_page_body() {
  # threads_page_body <nodes> <hasNext 0/1> <cursor-or-empty>
  local hnj="false" cj="null"
  [[ "$2" == 1 ]] && hnj=true
  [[ -n "$3" ]] && cj="\"$3\""
  printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]}}}}}' "$hnj" "$cj" "$1"
}

# Review-wait fixtures. The verdict query and this read are separate files.
waitq() { printf '%s' "$1" > "$root/wait-${2}_${3}-${4}.json"; }
wait_reviews_page() { printf '%s' "$1" > "$root/wait-reviews-${2}_${3}-${4}-${5}.json"; }
wait_comments_page() { printf '%s' "$1" > "$root/wait-comments-${2}_${3}-${4}-${5}.json"; }

author_json() {
  # $1 login. $2 optional raw extra inside the object, starting with a comma.
  printf '{"login":"%s"%s}' "$1" "${2:-}"
}
review_node() { printf '{"author":%s}' "$(author_json "$@")"; }
comment_node() { printf '{"author":%s}' "$(author_json "$@")"; }

wait_body() {
  # wait_body <isDraft true|false> <createdAt> <review-nodes> <comment-nodes> \
  #   [reviews-hasNext 0/1] [reviews-cursor] [comments-hasNext 0/1] [comments-cursor]
  local draftj="false" rhnj="false" chnj="false" rcj="null" ccj="null"
  [[ "$1" == true ]] && draftj=true
  [[ "${5:-0}" == 1 ]] && rhnj=true
  [[ "${7:-0}" == 1 ]] && chnj=true
  [[ -n "${6:-}" ]] && rcj="\"$6\""
  [[ -n "${8:-}" ]] && ccj="\"$8\""
  printf '{"data":{"repository":{"pullRequest":{"isDraft":%s,"createdAt":"%s","reviews":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]},"comments":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]}}}}}' \
    "$draftj" "$2" "$rhnj" "$rcj" "$3" "$chnj" "$ccj" "$4"
}

wait_conn_page() {
  # wait_conn_page <reviews|comments> <nodes> <hasNext 0/1> <cursor-or-empty>
  local hnj="false" cj="null"
  [[ "$3" == 1 ]] && hnj=true
  [[ -n "$4" ]] && cj="\"$4\""
  printf '{"data":{"repository":{"pullRequest":{"%s":{"pageInfo":{"hasNextPage":%s,"endCursor":%s},"nodes":[%s]}}}}}' \
    "$1" "$hnj" "$cj" "$2"
}

NOW_WAIT=2026-12-02T12:00:00Z

# Green checks, one open non-draft pull request, and a review-wait payload.
arm_wait() {
  # arm_wait <repo> <number> <isDraft true|false> <createdAt> <review-nodes> <comment-nodes> [checks-json]
  local repo=$1 number=$2 draft=$3 created=$4 reviews=$5 comments=$6 checks_json=${7:-'[{"name":"tests","bucket":"pass"}]'}
  local owner=${repo%%/*} name=${repo##*/}
  prs "[{\"number\":${number},\"author\":{\"login\":\"acme\"},\"headRefOid\":\"${SHA}\"}]" "$repo"
  checks "$checks_json" "$repo" "$number"
  gql "$(gql_body "$reviews" "")" "$owner" "$name" "$number"
  waitq "$(wait_body "$draft" "$created" "$reviews" "$comments")" "$owner" "$name" "$number"
}

tname="green checks and zero unresolved threads, with an approval on the head, is ready"
prs '[{"number":1,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/alpha
checks '[{"name":"tests","bucket":"pass"},{"name":"lint","bucket":"pass"}]' o/alpha 1
gql "$(gql_body "$(review coderabbitai APPROVED 2026-11-01T00:00:00Z "$SHA")" "")" o alpha 1
run_script o/alpha
assert_status 0
grep -Fqx "o/alpha#1 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:APPROVED threads=0 verdict=ready" "$stdout_file" \
  || fail "expected a ready line, got: $(cat "$stdout_file")"
pass

tname="green checks with an unresolved thread is open-threads, even with an approval"
prs '[{"number":2,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/beta
checks '[{"name":"tests","bucket":"pass"}]' o/beta 2
gql "$(gql_body "$(review coderabbitai APPROVED 2026-11-01T00:00:00Z "$SHA")" "$(thread false),$(thread true)")" o beta 2
run_script o/beta
assert_status 0
grep -Fqx "o/beta#2 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:APPROVED threads=1 verdict=open-threads" "$stdout_file" \
  || fail "expected an open-threads line, got: $(cat "$stdout_file")"
pass

tname="a failing check is failing-ci, naming the check (no factory.yml: every reported check is judged)"
prs '[{"number":3,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/gamma
checks '[{"name":"tests","bucket":"pass"},{"name":"ShellCheck","bucket":"fail"}]' o/gamma 3
checks_rc 1 o/gamma 3
gql "$(gql_body "" "")" o gamma 3
run_script o/gamma
assert_status 0
grep -Fqx "o/gamma#3 author=acme head=${SHA:0:7} checks=failing(ShellCheck) reviews=- threads=0 verdict=failing-ci" "$stdout_file" \
  || fail "expected a failing-ci line, got: $(cat "$stdout_file")"
pass

tname="a pending check wins over an already-failed one"
prs '[{"number":4,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/delta
checks '[{"name":"tests","bucket":"fail"},{"name":"lint","bucket":"pending"}]' o/delta 4
checks_rc 8 o/delta 4
gql "$(gql_body "" "")" o delta 4
run_script o/delta
assert_status 0
grep -Fqx "o/delta#4 author=acme head=${SHA:0:7} checks=pending reviews=- threads=0 verdict=pending" "$stdout_file" \
  || fail "expected a pending line, got: $(cat "$stdout_file")"
pass

tname="no checks at all is none, and reads as pending"
prs '[{"number":5,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/epsilon
checks '[]' o/epsilon 5
checks_rc 1 o/epsilon 5
gql "$(gql_body "" "")" o epsilon 5
run_script o/epsilon
assert_status 0
grep -Fqx "o/epsilon#5 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending" "$stdout_file" \
  || fail "expected a none/pending line, got: $(cat "$stdout_file")"
pass

tname="green checks, zero threads, but no review at all on the head is needs-review, not ready"
prs '[{"number":6,"author":{"login":"dependabot[bot]"},"headRefOid":"'"$SHA"'"}]' o/zeta
checks '[{"name":"tests","bucket":"pass"}]' o/zeta 6
gql "$(gql_body "" "")" o zeta 6
run_script o/zeta
assert_status 0
grep -Fqx "o/zeta#6 author=dependabot[bot] head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review" "$stdout_file" \
  || fail "expected the needs-review line, got: $(cat "$stdout_file")"
pass

tname="an older commit's approval never counts, so this reads as needs-review too"
OTHER=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
prs '[{"number":7,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/eta
checks '[{"name":"tests","bucket":"pass"}]' o/eta 7
gql "$(gql_body "$(review coderabbitai APPROVED 2026-11-01T00:00:00Z "$OTHER")" "")" o eta 7
run_script o/eta
assert_status 0
grep -Fqx "o/eta#7 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review" "$stdout_file" \
  || fail "expected the stale-approval line to show no reviews and needs-review, got: $(cat "$stdout_file")"
pass

tname="only the latest review per author on the head commit counts"
prs '[{"number":8,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/theta
checks '[{"name":"tests","bucket":"pass"}]' o/theta 8
gql "$(gql_body "$(review coderabbitai CHANGES_REQUESTED 2026-11-01T00:00:00Z "$SHA"),$(review coderabbitai APPROVED 2026-11-02T00:00:00Z "$SHA")" "")" o theta 8
run_script o/theta
assert_status 0
grep -Fqx "o/theta#8 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:APPROVED threads=0 verdict=ready" "$stdout_file" \
  || fail "expected the latest review to win, got: $(cat "$stdout_file")"
pass

tname="a latest CHANGES_REQUESTED review on the head blocks ready, even with zero threads"
prs '[{"number":9,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/iota
checks '[{"name":"tests","bucket":"pass"}]' o/iota 9
gql "$(gql_body "$(review coderabbitai CHANGES_REQUESTED 2026-11-01T00:00:00Z "$SHA")" "")" o iota 9
run_script o/iota
assert_status 0
grep -Fqx "o/iota#9 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:CHANGES_REQUESTED threads=0 verdict=changes-requested" "$stdout_file" \
  || fail "expected a changes-requested line, got: $(cat "$stdout_file")"
pass

tname="a failing optional check (not in factory.yml's required_checks) is ignored"
prs '[{"number":10,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/kappa2
factory_yml "$(printf 'required_checks:\n  - tests\n')" o/kappa2 main
checks '[{"name":"tests","bucket":"pass"},{"name":"optional-lint","bucket":"fail"}]' o/kappa2 10
checks_rc 1 o/kappa2 10
gql "$(gql_body "$(review acme APPROVED 2026-11-01T00:00:00Z "$SHA")" "")" o kappa2 10
run_script o/kappa2
assert_status 0
grep -Fqx "o/kappa2#10 author=acme head=${SHA:0:7} checks=green reviews=acme:APPROVED threads=0 verdict=ready" "$stdout_file" \
  || fail "expected the optional check's failure to be ignored, got: $(cat "$stdout_file")"
pass

tname="a required check (from factory.yml) that never reported is pending, not ignored"
prs '[{"number":11,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/lambda2
factory_yml "$(printf 'required_checks:\n  - tests\n  - lint\n')" o/lambda2 main
checks '[{"name":"tests","bucket":"pass"}]' o/lambda2 11
gql "$(gql_body "" "")" o lambda2 11
run_script o/lambda2
assert_status 0
grep -Fqx "o/lambda2#11 author=acme head=${SHA:0:7} checks=pending reviews=- threads=0 verdict=pending" "$stdout_file" \
  || fail "expected the missing required check to read as pending, got: $(cat "$stdout_file")"
pass

tname="a required_checks list with a non-string item is rejected whole, falling back to judging every check"
prs '[{"number":12,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/xi
factory_yml "$(printf 'required_checks:\n  - tests\n  - true\n')" o/xi main
checks '[{"name":"tests","bucket":"pass"},{"name":"extra-check","bucket":"fail"}]' o/xi 12
checks_rc 1 o/xi 12
gql "$(gql_body "" "")" o xi 12
run_script o/xi
assert_status 0
grep -Fqx "o/xi#12 author=acme head=${SHA:0:7} checks=failing(extra-check) reviews=- threads=0 verdict=failing-ci" "$stdout_file" \
  || fail "expected the invalid required_checks list to fall back to judging every check, got: $(cat "$stdout_file")"
pass

tname="a failed factory.yml read that is not a confirmed 404 is pending, not ready, even with every reported check green and an approval"
prs '[{"number":14,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/pi
factory_yml_fail "gh: Bad Gateway (HTTP 502)" o/pi main
checks '[{"name":"tests","bucket":"pass"}]' o/pi 14
gql "$(gql_body "$(review acme APPROVED 2026-11-01T00:00:00Z "$SHA")" "")" o pi 14
run_script o/pi
assert_status 0
grep -Fqx "o/pi#14 author=acme head=${SHA:0:7} checks=pending reviews=acme:APPROVED threads=0 verdict=pending" "$stdout_file" \
  || fail "expected an unknown required-check set (not a confirmed-missing file) to read as pending, got: $(cat "$stdout_file")"
pass

tname="a confirmed-missing factory.yml (404) still falls back to judging every reported check"
prs '[{"number":15,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/rho
checks '[{"name":"tests","bucket":"pass"}]' o/rho 15
gql "$(gql_body "$(review acme APPROVED 2026-11-01T00:00:00Z "$SHA")" "")" o rho 15
run_script o/rho
assert_status 0
grep -Fqx "o/rho#15 author=acme head=${SHA:0:7} checks=green reviews=acme:APPROVED threads=0 verdict=ready" "$stdout_file" \
  || fail "expected a confirmed-missing factory.yml to fall back to judging every reported check, got: $(cat "$stdout_file")"
pass

tname="a COMMENTED-only review on the head is needs-review, not ready"
prs '[{"number":13,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/omicron
checks '[{"name":"tests","bucket":"pass"}]' o/omicron 13
gql "$(gql_body "$(review coderabbitai COMMENTED 2026-11-01T00:00:00Z "$SHA")" "")" o omicron 13
run_script o/omicron
assert_status 0
grep -Fqx "o/omicron#13 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:COMMENTED threads=0 verdict=needs-review" "$stdout_file" \
  || fail "expected a comment-only review to leave the pull request needs-review, got: $(cat "$stdout_file")"
pass

tname="reviews and reviewThreads each paginate past their first page with their own cursor"
prs '[{"number":1,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/mu
checks '[{"name":"tests","bucket":"pass"}]' o/mu 1
gql "$(gql_body "$(review alice APPROVED 2026-11-01T00:00:00Z "$SHA")" "$(thread true)" 1 rcur1 1 tcur1)" o mu 1
gql_page "$(reviews_page_body "$(review bob CHANGES_REQUESTED 2026-11-02T00:00:00Z "$SHA")" 0 "")" o mu 1 rcur1
gql_page "$(threads_page_body "$(thread false)" 0 "")" o mu 1 tcur1
run_script o/mu
assert_status 0
grep -Fqx "o/mu#1 author=acme head=${SHA:0:7} checks=green reviews=alice:APPROVED,bob:CHANGES_REQUESTED threads=1 verdict=open-threads" "$stdout_file" \
  || fail "expected both pages merged (bob's review and the second unresolved thread), got: $(cat "$stdout_file")"
pass

tname="a repeated pagination cursor on reviews is a hard failure, not an infinite loop"
prs '[{"number":16,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/sigma
checks '[{"name":"tests","bucket":"pass"}]' o/sigma 16
gql "$(gql_body "$(review alice APPROVED 2026-11-01T00:00:00Z "$SHA")" "" 1 rcur1)" o sigma 16
gql_page "$(reviews_page_body "$(review bob CHANGES_REQUESTED 2026-11-02T00:00:00Z "$SHA")" 1 rcur1)" o sigma 16 rcur1
run_script o/sigma
assert_status 7
pass

tname="a full page of open pull requests (at or past the old 200-item cap) is not treated as an error"
lambda_prs="["
for n in $(seq 1 205); do
  [[ "$n" -gt 1 ]] && lambda_prs+=","
  lambda_prs+="{\"number\":$n,\"author\":{\"login\":\"acme\"},\"headRefOid\":\"$SHA\"}"
done
lambda_prs+="]"
printf '%s' "$lambda_prs" > "$root/prs-o_nu.json"
printf '%s' "$(gql_body "" "")" > "$root/gql-default.json"
run_script o/nu
assert_status 0
line_count=$(wc -l < "$stdout_file")
[[ "$line_count" -eq 205 ]] || fail "expected 205 lines, got $line_count"
grep -Fqx "o/nu#1 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending" "$stdout_file" \
  || fail "expected the first pull request's line, got: $(head -n3 "$stdout_file")"
grep -Fqx "o/nu#205 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending" "$stdout_file" \
  || fail "expected the last pull request's line, got: $(tail -n3 "$stdout_file")"
pass

tname="default repos, no arguments"
: > "$log"
status=0
FACTORY_REPOS="acme/software-factory acme/line acme/gh-factory acme/activity-feed" \
  "$script" > "$stdout_file" 2> "$stderr_file" || status=$?
assert_status 0
for r in acme/software-factory acme/line acme/gh-factory acme/activity-feed; do
  grep -qF "$(printf 'pr\x1flist\x1f--repo\x1f%s\x1f--state\x1fopen\x1f--limit\x1f1000\x1f--json\x1fnumber,author,headRefOid,baseRefName' "$r")" "$log" \
    || fail "did not list $r by default"
done
pass

tname="FACTORY_REPOS defaults to FACTORY_HOME_REPO"
: > "$log"
status=0
(unset FACTORY_REPOS GITHUB_REPOSITORY; export FACTORY_HOME_REPO=o/home
  exec "$script" > "$stdout_file" 2> "$stderr_file") || status=$?
assert_status 0
grep -qF "$(printf 'pr\x1flist\x1f--repo\x1f%s\x1f--state\x1fopen' o/home)" "$log" \
  || fail "did not list FACTORY_HOME_REPO by default"
[[ $(grep -c "$(printf 'pr\x1flist\x1f')" "$log") -eq 1 ]] || fail "listed more than FACTORY_HOME_REPO"
pass

tname="no default repo is a usage error"
: > "$log"
status=0
(unset FACTORY_REPOS GITHUB_REPOSITORY FACTORY_HOME_REPO
  exec "$script" > "$stdout_file" 2> "$stderr_file") || status=$?
assert_status 2
assert_no_output
pass

tname="a bad repo argument is a usage error"
run_script "not-a-repo"
assert_status 2
assert_no_output
[[ ! -s "$log" ]] || fail "gh was called for a bad repo argument"
pass

tname="read-only: no gh write call is ever made"
prs '[{"number":9,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/xi2
checks '[{"name":"tests","bucket":"pass"}]' o/xi2 9
gql "$(gql_body "" "")" o xi2 9
run_script o/xi2
assert_status 0
[[ -s "$log" ]] || fail "gh was never called"
# One of the logged calls carries the GraphQL query body, which can contain
# a real newline, so a per-newline scan is unsafe here. None of this
# script's allowed calls (pr list, pr checks, the factory.yml contents
# read, api graphql reviews/threads reads, and the changed-file read) ever carries one of these write
# verbs as a \x1f-delimited token, so their presence anywhere in the log
# means an unexpected call was made.
if grep -Eq $'(^|\x1f)(comment|edit|merge|close|label|delete|push|ready|mutation)($|\x1f)' "$log"; then
  fail "gh log has a write-shaped call: $(cat "$log")"
fi
pass

# --- review wait -------------------------------------------------------------
# waiting=<hours> for a green, non-draft pull request with no human review or
# issue comment. waiting-human only when the unrounded wait is over the
# threshold (default 24h). Drafts and non-green checks are not flagged.
# Bot-only activity is still waiting. The clock is FACTORY_REVIEW_WAIT_NOW.

expect_status_line() {
  grep -Fqx "$1" "$stdout_file" || fail "expected [$1], got: $(cat "$stdout_file")"
}

tname="green, non-draft, no human yet, under 24h prints waiting and stays needs-review"
arm_wait o/waitunder 1 false 2026-12-02T10:00:00Z "" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitunder
assert_status 0
expect_status_line "o/waitunder#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=2.0 verdict=needs-review"
pass

tname="a wait of exactly 24h prints waiting and is not waiting-human"
arm_wait o/waitexact 1 false 2026-12-01T12:00:00Z "" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitexact
assert_status 0
expect_status_line "o/waitexact#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=24.0 verdict=needs-review"
pass

tname="one second over 24h is waiting-human even though the hours still print 24.0"
arm_wait o/waitover 1 false 2026-12-01T11:59:59Z "" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitover
assert_status 0
expect_status_line "o/waitover#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=24.0 verdict=waiting-human"
pass

tname="a draft is not flagged, even after 48h with green checks and no human"
arm_wait o/waitdraft 1 true 2026-11-30T12:00:00Z "" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitdraft
assert_status 0
expect_status_line "o/waitdraft#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review"
pass

tname="pending checks are not flagged"
arm_wait o/waitpending 1 false 2026-11-30T12:00:00Z "" "" '[{"name":"tests","bucket":"pending"}]'
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitpending
assert_status 0
expect_status_line "o/waitpending#1 author=acme head=${SHA:0:7} checks=pending reviews=- threads=0 verdict=pending"
pass

tname="failing checks are not flagged"
arm_wait o/waitfail 1 false 2026-11-30T12:00:00Z "" "" '[{"name":"ShellCheck","bucket":"fail"}]'
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitfail
assert_status 0
expect_status_line "o/waitfail#1 author=acme head=${SHA:0:7} checks=failing(ShellCheck) reviews=- threads=0 verdict=failing-ci"
pass

tname="a human issue comment means it is not still waiting"
arm_wait o/waithuman 1 false 2026-11-30T12:00:00Z "" "$(comment_node ada),$(comment_node coderabbitai)"
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waithuman
assert_status 0
expect_status_line "o/waithuman#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review"
pass

tname="a human review means it is not still waiting"
arm_wait o/waitapproved 1 false 2026-11-30T12:00:00Z "$(review ada APPROVED 2026-11-01T00:00:00Z "$SHA")" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitapproved
assert_status 0
expect_status_line "o/waitapproved#1 author=acme head=${SHA:0:7} checks=green reviews=ada:APPROVED threads=0 verdict=ready"
pass

tname="a human review that the verdict query did not return is still a human look"
arm_wait o/waithidden 1 false 2026-11-30T12:00:00Z "" ""
waitq "$(wait_body false 2026-11-30T12:00:00Z "$(review_node ada)" "")" o waithidden 1
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waithidden
assert_status 0
expect_status_line "o/waithidden#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review"
pass

tname="a CodeRabbit approval under 24h stays ready and still prints waiting"
arm_wait o/waitbotunder 1 false 2026-12-02T10:00:00Z "$(review coderabbitai APPROVED 2026-11-01T00:00:00Z "$SHA")" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitbotunder
assert_status 0
expect_status_line "o/waitbotunder#1 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:APPROVED threads=0 waiting=2.0 verdict=ready"
pass

tname="a CodeRabbit approval over 24h is waiting-human, not ready"
arm_wait o/waitbotover 1 false 2026-12-01T06:00:00Z "$(review coderabbitai APPROVED 2026-11-01T00:00:00Z "$SHA")" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitbotover
assert_status 0
expect_status_line "o/waitbotover#1 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:APPROVED threads=0 waiting=30.0 verdict=waiting-human"
pass

tname="a bot change request over 24h is waiting-human"
arm_wait o/waitbotcr 1 false 2026-12-01T06:00:00Z "$(review coderabbitai CHANGES_REQUESTED 2026-11-01T00:00:00Z "$SHA")" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitbotcr
assert_status 0
expect_status_line "o/waitbotcr#1 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:CHANGES_REQUESTED threads=0 waiting=30.0 verdict=waiting-human"
pass

tname="an unresolved bot thread over 24h is waiting-human and still counts the thread"
arm_wait o/waitbotthread 1 false 2026-12-01T06:00:00Z "$(review coderabbitai COMMENTED 2026-11-01T00:00:00Z "$SHA")" ""
gql "$(gql_body "$(review coderabbitai COMMENTED 2026-11-01T00:00:00Z "$SHA")" "$(thread false)")" o waitbotthread 1
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitbotthread
assert_status 0
expect_status_line "o/waitbotthread#1 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:COMMENTED threads=1 waiting=30.0 verdict=waiting-human"
pass

tname="a human comment keeps a bot change request as changes-requested"
rev=$(review coderabbitai CHANGES_REQUESTED 2026-11-01T00:00:00Z "$SHA")
prs '[{"number":1,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/waithumancr
checks '[{"name":"tests","bucket":"pass"}]' o/waithumancr 1
gql "$(gql_body "$rev" "")" o waithumancr 1
waitq "$(wait_body false 2026-11-30T12:00:00Z "$(review_node coderabbitai)" "$(comment_node ada)")" o waithumancr 1
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waithumancr
assert_status 0
expect_status_line "o/waithumancr#1 author=acme head=${SHA:0:7} checks=green reviews=coderabbitai:CHANGES_REQUESTED threads=0 verdict=changes-requested"
pass

tname="bare known-bot comments are still waiting"
prs '[
  {"number":1,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":2,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":3,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":4,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}
]' o/waitbots
n=1
for login in coderabbitai dependabot github-actions software-factory-line; do
  checks '[{"name":"tests","bucket":"pass"}]' o/waitbots "$n"
  gql "$(gql_body "" "")" o waitbots "$n"
  waitq "$(wait_body false 2026-12-01T06:00:00Z "" "$(comment_node "$login")")" o waitbots "$n"
  n=$((n + 1))
done
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitbots
assert_status 0
n=1
for login in coderabbitai dependabot github-actions software-factory-line; do
  expect_status_line "o/waitbots#${n} author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=30.0 verdict=waiting-human"
  n=$((n + 1))
done
pass

tname="other bot marks from the shared rule are still waiting"
prs '[
  {"number":1,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":2,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":3,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":4,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"},
  {"number":5,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}
]' o/waitmarks
n=1
for node in \
  "$(comment_node CodeRabbitAI)" \
  "$(comment_node 'github-actions[bot]')" \
  "$(comment_node 'some-app[bot]')" \
  "$(comment_node weekly-digest ',"__typename":"Bot"')" \
  "$(comment_node pat ',"is_bot":true')"
do
  checks '[{"name":"tests","bucket":"pass"}]' o/waitmarks "$n"
  gql "$(gql_body "" "")" o waitmarks "$n"
  waitq "$(wait_body false 2026-12-01T06:00:00Z "" "$node")" o waitmarks "$n"
  n=$((n + 1))
done
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitmarks
assert_status 0
n=1
while [[ "$n" -le 5 ]]; do
  expect_status_line "o/waitmarks#${n} author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=30.0 verdict=waiting-human"
  n=$((n + 1))
done
pass

tname="a human comment on the second comments page is not still waiting"
arm_wait o/waitcpage 1 false 2026-11-30T12:00:00Z "" "$(comment_node coderabbitai)"
waitq "$(wait_body false 2026-11-30T12:00:00Z "" "$(comment_node coderabbitai)" 0 "" 1 cmt1)" o waitcpage 1
wait_comments_page "$(wait_conn_page comments "$(comment_node ada)" 0 "")" o waitcpage 1 cmt1
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitcpage
assert_status 0
expect_status_line "o/waitcpage#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review"
pass

tname="a human review on the second reviews page is not still waiting"
arm_wait o/waitrpage 1 false 2026-11-30T12:00:00Z "" ""
waitq "$(wait_body false 2026-11-30T12:00:00Z "$(review_node coderabbitai)" "" 1 rpage1)" o waitrpage 1
wait_reviews_page "$(wait_conn_page reviews "$(review_node ada)" 0 "")" o waitrpage 1 rpage1
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/waitrpage
assert_status 0
expect_status_line "o/waitrpage#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 verdict=needs-review"
pass

tname="FACTORY_REVIEW_WAIT_HOURS lowers the threshold"
arm_wait o/waithours 1 false 2026-12-02T10:00:00Z "" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT FACTORY_REVIEW_WAIT_HOURS=1 run_script o/waithours
assert_status 0
expect_status_line "o/waithours#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=2.0 verdict=waiting-human"
pass

tname="FACTORY_REVIEW_WAIT_HOURS raises the threshold"
arm_wait o/waithours2 1 false 2026-12-01T06:00:00Z "" ""
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT FACTORY_REVIEW_WAIT_HOURS=48 run_script o/waithours2
assert_status 0
expect_status_line "o/waithours2#1 author=acme head=${SHA:0:7} checks=green reviews=- threads=0 waiting=30.0 verdict=needs-review"
pass

tname="a bad FACTORY_REVIEW_WAIT_HOURS is a usage error"
FACTORY_REVIEW_WAIT_HOURS=nope run_script o/alpha
assert_status 2
assert_no_output
[[ ! -s "$log" ]] || fail "gh was called for a bad review-wait threshold"
pass

tname="a bad FACTORY_REVIEW_WAIT_NOW is a usage error"
FACTORY_REVIEW_WAIT_NOW=yesterday run_script o/alpha
assert_status 2
assert_no_output
[[ ! -s "$log" ]] || fail "gh was called for a bad review-wait clock"
pass

tname="bot rule is the metrics script's author_is_bot module"
grep -q 'from author_is_bot import' "$script" || fail "pr-status does not import author_is_bot"
grep -q 'from author_is_bot import' "$here/factory-pr-metrics.sh" || fail "metrics does not import author_is_bot"
if grep -n 'KNOWN_BOT_LOGINS' "$script" "$here/factory-pr-metrics.sh"; then
  fail "a script keeps its own known-bot set"
fi
python3 - "$here" << 'PY' || fail "author_is_bot disagreed with the shared rule"
import sys
sys.path.insert(0, sys.argv[1])
from author_is_bot import author_is_bot, KNOWN_BOT_LOGINS
need = {"coderabbitai", "dependabot", "github-actions", "software-factory-line"}
if set(KNOWN_BOT_LOGINS) != need:
    raise SystemExit("known-bot set drifted")
for name in need:
    if not author_is_bot({"login": name}):
        raise SystemExit(name)
    if not author_is_bot({"login": name + "[bot]", "is_bot": False}):
        raise SystemExit(name + "[bot]")
    if not author_is_bot({"login": name.upper()}):
        raise SystemExit(name.upper())
if not author_is_bot({"login": "weekly-digest", "__typename": "Bot"}):
    raise SystemExit("typename")
if not author_is_bot({"login": "weekly-digest", "type": "Bot"}):
    raise SystemExit("type")
if not author_is_bot({"login": "some-app[bot]", "is_bot": False}):
    raise SystemExit("suffix")
if author_is_bot({"login": "ada", "is_bot": False}):
    raise SystemExit("ada was a bot")
if author_is_bot({"login": "ada"}):
    raise SystemExit("ada was a bot")
if not author_is_bot(None):
    raise SystemExit("missing author")
if not author_is_bot({"login": "weekly-digest"}, {"weekly-digest"}):
    raise SystemExit("looked up")
PY
pass

tname="tier is advisory in the header and comes from this checkout"
grep -Fq "tier is advisory ordering only. It never merges, never labels" "$script" \
  || fail "header does not say the tier is advisory and never merges"
grep -Fq "factory:merge, and never skips review." "$script" \
  || fail "header does not say the tier never labels factory:merge or skips review"
grep -Fq "The tier is computed from the factory's own checkout of" "$script" \
  || fail "header does not name the factory checkout"
grep -Fq "the default branch, not from files in the pull request" "$script" \
  || fail "header does not say the tier ignores files in the pull request"
grep -Fq "so a list of 3000 is high: count file" "$script" \
  || fail "header does not say a 3000-file pulls list is high"
grep -Fq "tab, newline, carriage" "$script" \
  || fail "header does not say @tsv escapes are decoded before classification"
pass

tname="an empty changed-file list is tier=medium, and the rest of the line is unchanged"
prs '[{"number":31,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier0
gql "$(gql_body "" "")" o tier0 31
run_raw o/tier0
assert_status 0
grep -Fqx "o/tier0#31 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=medium" "$stdout_file" \
  || fail "expected tier=medium on an empty file list, got: $(cat "$stdout_file")"
pass

tname="only a metrics file is tier=low"
prs '[{"number":32,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier1
pr_files $'metrics/2026-11-30.md\t' o/tier1 32
gql "$(gql_body "" "")" o tier1 32
run_raw o/tier1
assert_status 0
grep -Fqx "o/tier1#32 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=low" "$stdout_file" \
  || fail "expected tier=low, got: $(cat "$stdout_file")"
pass

tname="a metrics file plus scripts/watcher/watch.sh is tier=high"
prs '[{"number":33,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier2
pr_files $'metrics/2026-11-30.md\t\nscripts/watcher/watch.sh\t' o/tier2 33
gql "$(gql_body "" "")" o tier2 33
run_raw o/tier2
assert_status 0
grep -Fqx "o/tier2#33 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected tier=high, got: $(cat "$stdout_file")"
pass

tname="a path with a space stays low, and a non-ASCII protected path is high"
prs '[{"number":34,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier3
pr_files $'metrics/week notes.md\t' o/tier3 34
gql "$(gql_body "" "")" o tier3 34
run_raw o/tier3
assert_status 0
grep -Fqx "o/tier3#34 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=low" "$stdout_file" \
  || fail "expected a spaced metrics path to stay low, got: $(cat "$stdout_file")"
prs '[{"number":35,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier4
pr_files $'agents/roles/révision.md\t' o/tier4 35
gql "$(gql_body "" "")" o tier4 35
run_raw o/tier4
assert_status 0
grep -Fqx "o/tier4#35 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected a non-ASCII agents/roles path to be high, got: $(cat "$stdout_file")"
pass

# A rename is two names. pr-status passes both the new filename and
# previous_filename. docs/renamed.md alone is low; the old watcher path
# makes the tier high, which is how this proves both names were passed in.
tname="a rename passes both names, so an old high path stays high"
alone=$(printf '%s\0' "docs/renamed.md" | "$here/risk-tier.sh")
[[ "$alone" == "low" ]] || fail "control: the new name alone should be low, got: $alone"
prs '[{"number":36,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/tier5
compare_tsv $'docs/renamed.md\tscripts/watcher/watch.sh' o/tier5
gql "$(gql_body "" "")" o tier5 36
run_raw o/tier5
assert_status 0
grep -Fqx "o/tier5#36 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected the rename's old path to make the tier high, got: $(cat "$stdout_file")"
grep -Fq "repos/o/tier5/compare/main...${SHA}" "$log" \
  || fail "did not read the compare file list"
pass

tname="the compare filter keeps a rename's old name and treats 300 files as truncated"
[[ -n "${JQ:-}" && -x "$JQ" ]] || fail "jq is required"
[[ -n "${COMPARE_FILTER:-}" ]] || fail "could not read compare_files_filter from pr-status.sh"
one=$("$JQ" -r "$COMPARE_FILTER" << 'JSON'
{"files":[{"filename":"docs/renamed.md","previous_filename":"scripts/watcher/watch.sh"}]}
JSON
)
[[ "$one" == $'docs/renamed.md\tscripts/watcher/watch.sh' ]] \
  || fail "rename columns: [$one]"
empty=$("$JQ" -r "$COMPARE_FILTER" << 'JSON'
{"files":[]}
JSON
)
[[ -z "$empty" ]] || fail "empty files should print nothing, got: [$empty]"
missing=$("$JQ" -r "$COMPARE_FILTER" << 'JSON'
{}
JSON
)
[[ "$missing" == "#TIER truncated" ]] || fail "missing files should truncate, got: [$missing]"
big=$(python3 -c 'import json; print(json.dumps({"files":[{"filename":"docs/a.md","previous_filename":None} for _ in range(300)]}))')
cap=$("$JQ" -r "$COMPARE_FILTER" <<< "$big")
[[ "$cap" == "#TIER truncated" ]] || fail "300 files should truncate, got: [$cap]"
small=$(python3 -c 'import json; print(json.dumps({"files":[{"filename":"docs/a.md","previous_filename":None} for _ in range(299)]}))')
under=$("$JQ" -r "$COMPARE_FILTER" <<< "$small")
[[ "$under" != "#TIER truncated" ]] || fail "299 files should not truncate"
count=$(printf '%s\n' "$under" | wc -l)
count=${count//[[:space:]]/}
[[ "$count" == "299" ]] || fail "expected 299 lines, got $count"
pass

tname="a compare list at the 300-file cap is tier=high"
prs '[{"number":37,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/tier6
compare_tsv '#TIER truncated' o/tier6
gql "$(gql_body "" "")" o tier6 37
run_raw o/tier6
assert_status 0
grep -Fqx "o/tier6#37 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected a truncated file list to be high, got: $(cat "$stdout_file")"
pass

tname="a pulls-files list at the 3000-file cap is tier=high, 2999 low files stay low"
prs '[{"number":39,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier8
python3 -c 'import sys; sys.stdout.write("metrics/a.md\t\n" * 3000)' > "$root/files-o_tier8-39.tsv"
gql "$(gql_body "" "")" o tier8 39
run_raw o/tier8
assert_status 0
grep -Fqx "o/tier8#39 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected 3000 pull-file records to be high, got: $(cat "$stdout_file")"
prs '[{"number":40,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier9
python3 -c 'import sys; sys.stdout.write("metrics/a.md\t\n" * 2999)' > "$root/files-o_tier9-40.tsv"
gql "$(gql_body "" "")" o tier9 40
run_raw o/tier9
assert_status 0
grep -Fqx "o/tier9#40 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=low" "$stdout_file" \
  || fail "expected 2999 low pull-file records to stay low, got: $(cat "$stdout_file")"
pass

# jq @tsv escapes a tab in a filename as the two characters \t. The
# classifier must see the real tab so docs/<tab>auth.md is high, not low.
tname="a TSV-escaped tab in a path is decoded before classification"
prs '[{"number":41,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier10
pr_files $'docs/\\tauth.md\t' o/tier10 41
gql "$(gql_body "" "")" o tier10 41
run_raw o/tier10
assert_status 0
grep -Fqx "o/tier10#41 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected a TSV-escaped tab before auth to be high, got: $(cat "$stdout_file")"
# A rename still passes both names after decode. The new name is low;
# the old watcher path, with a space, keeps the tier high.
prs '[{"number":42,"author":{"login":"acme"},"headRefOid":"'"$SHA"'"}]' o/tier11
pr_files $'docs/new name.md\tscripts/watcher/old name.sh' o/tier11 42
gql "$(gql_body "" "")" o tier11 42
run_raw o/tier11
assert_status 0
grep -Fqx "o/tier11#42 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected a spaced rename old path to stay high after decode, got: $(cat "$stdout_file")"
pass

# The compare filter also uses @tsv. Run that filter on a filename that
# contains a real tab, then classify the filter's own output, so both API
# filters are covered rather than only a hand-written pulls-files fixture.
tname="the compare filter's @tsv output is decoded before classification"
[[ -n "${JQ:-}" && -x "$JQ" ]] || fail "jq is required"
[[ -n "${COMPARE_FILTER:-}" ]] || fail "could not read compare_files_filter from pr-status.sh"
cmp_tsv=$("$JQ" -r "$COMPARE_FILTER" << 'JSON'
{"files":[{"filename":"docs/\tauth.md","previous_filename":""}]}
JSON
)
prs '[{"number":43,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/tier12
compare_tsv "$cmp_tsv" o/tier12
gql "$(gql_body "" "")" o tier12 43
run_raw o/tier12
assert_status 0
grep -Fqx "o/tier12#43 author=acme head=${SHA:0:7} checks=none reviews=- threads=0 verdict=pending tier=high" "$stdout_file" \
  || fail "expected the compare filter's escaped tab before auth to be high, got: $(cat "$stdout_file")"
grep -Fq "repos/o/tier12/compare/main...${SHA}" "$log" \
  || fail "did not read the compare file list"
pass

tname="a failed changed-file read exits 7 and prints no status line"
prs '[{"number":38,"author":{"login":"acme"},"headRefOid":"'"$SHA"'","baseRefName":"main"}]' o/tier7
compare_fail o/tier7
gql "$(gql_body "" "")" o tier7 38
run_raw o/tier7
assert_status 7
assert_no_output
pass

# Stale flag: no commit and no review for more than 7 days. Fixtures add the
# commits and lastReview fields to an ordinary review-wait payload.
stale_wait() {
  # stale_wait <repo> <number> <committedDate> [lastReview submittedAt]
  local repo=$1 number=$2 committed=$3 reviewed=${4:-}
  local owner=${repo%%/*} name=${repo##*/} rv=""
  arm_wait "$repo" "$number" false 2026-11-01T00:00:00Z "" ""
  [[ -z "$reviewed" ]] || rv="{\"submittedAt\":\"$reviewed\"}"
  waitq "$(wait_body false 2026-11-01T00:00:00Z "" "" | python3 -c '
import json, sys
d = json.load(sys.stdin)
pr = d["data"]["repository"]["pullRequest"]
pr["commits"] = {"nodes": [{"commit": {"committedDate": sys.argv[1]}}]}
pr["lastReview"] = {"nodes": [json.loads(sys.argv[2])] if sys.argv[2] else []}
print(json.dumps(d))' "$committed" "$rv")" "$owner" "$name" "$number"
}

tname="an open pull request idle for more than 7 days is flagged stale"
stale_wait o/staleold 1 2026-11-20T00:00:00Z
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/staleold
assert_status 0
grep -Eq 'o/staleold#1 .* stale=12 verdict=' "$stdout_file" \
  || fail "expected stale=12, got: $(cat "$stdout_file")"
pass

tname="a recently active pull request is not flagged stale"
stale_wait o/stalenew 1 2026-11-20T00:00:00Z 2026-12-01T00:00:00Z
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/stalenew
assert_status 0
grep -q 'stale=' "$stdout_file" && fail "recent review should clear stale: $(cat "$stdout_file")"
stale_wait o/stalenew 2 2026-12-01T00:00:00Z
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/stalenew
grep -q 'stale=' "$stdout_file" && fail "recent commit should not be stale: $(cat "$stdout_file")"
pass

tname="exactly 7 days idle is not stale; just over is"
stale_wait o/staleedge 1 2026-11-25T12:00:00Z
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/staleedge
grep -q 'stale=' "$stdout_file" && fail "exactly 7d is not stale: $(cat "$stdout_file")"
stale_wait o/staleedge 1 2026-11-25T11:59:59Z
FACTORY_REVIEW_WAIT_NOW=$NOW_WAIT run_script o/staleedge
grep -q ' stale=7 ' "$stdout_file" || fail "expected stale=7: $(cat "$stdout_file")"
pass

tname="a gh pr list failure is reported"
rm -f "$root/prs-o_omicron.json"
cat > "$bin/gh" << 'FAKE2'
#!/usr/bin/env bash
exit 1
FAKE2
chmod +x "$bin/gh"
run_script o/omicron
assert_status 7
assert_no_output
pass

echo "ok  pr-status tests"
