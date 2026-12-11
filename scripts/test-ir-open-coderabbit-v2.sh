#!/usr/bin/env bash
# Independent review must not stay PASS while CodeRabbit findings on the
# current head are still open (#451). Offline: a fake gh, no network.
# Does not change any existing test. ShellCheck covers this file.
# shellcheck disable=SC1091
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root=$(cd "$here/.." && pwd)
src=$root/scripts/watcher/watch.sh
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

tname=startup
fail() { printf 'FAIL (%s): %s\n' "$tname" "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$tname"; }

export FACTORY_WATCH_ROOT=$work/root
export FACTORY_BUDGET_FILE=$work/budget.json
export FACTORY_LEDGER_FILE=$work/ledger.csv
export FACTORY_HOME_REPO=acme/software-factory
export FACTORY_REPOS=acme/software-factory
unset FACTORY_BLOCKED_OWNERS FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE GH_TOKEN GITHUB_TOKEN || true
export GH_DIR=$work/gh
export GH_LOG=$work/gh.log
mkdir -p "$GH_DIR" "$FACTORY_WATCH_ROOT/state" "$work/bin"
printf '%s\n' '{"max_grok_build_runs_per_week":20,"max_grok_build_runs_per_day":20,"max_runs_per_loop":5,"max_coderabbit_requests_per_hour":8}' > "$FACTORY_BUDGET_FILE"

cat > "$work/bin/gh" << 'ENDGH'
#!/usr/bin/env bash
set -u
printf '%s\n' "$*" >> "${GH_LOG:?}"
cmd=${1:-}
shift || true
case "$cmd" in
  api)
    sub=${1:-}
    if [[ $sub == graphql ]]; then
      [[ ! -f ${GH_DIR}/threads.fail ]] || exit 1
      cat "${GH_DIR}/threads.json"
      exit 0
    fi
    filter=""
    path=""
    while [[ $# -gt 0 ]]; do
      case "$1" in
        --paginate) shift ;;
        --jq) filter=${2:-}; shift 2 ;;
        -f|--raw-field|-F) shift 2 ;;
        repos/*) path=$1; shift ;;
        *) shift ;;
      esac
    done
    case "$path" in
      repos/*/pulls/*/reviews)
        [[ ! -f ${GH_DIR}/reviews.fail ]] || exit 1
        if [[ -n $filter ]]; then
          jq -c "$filter" "${GH_DIR}/reviews.json"
        else
          cat "${GH_DIR}/reviews.json"
        fi
        ;;
      *)
        printf 'unexpected api %s\n' "$path" >&2
        exit 99
        ;;
    esac
    ;;
  pr)
    sub=${1:-}
    shift || true
    if [[ $sub == comment ]]; then
      body=""
      while [[ $# -gt 0 ]]; do
        case "$1" in
          --body) body=${2:-}; shift 2 ;;
          *) shift ;;
        esac
      done
      printf '%s\n' "$body" > "${GH_DIR}/last-comment.txt"
      exit 0
    fi
    printf 'unexpected pr %s\n' "$sub" >&2
    exit 99
    ;;
  *)
    printf 'unexpected gh %s\n' "$cmd" >&2
    exit 99
    ;;
esac
ENDGH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH"

# shellcheck source=scripts/watcher/watch.sh
source "$src"
REPO=acme/software-factory
PR=451
# shellcheck disable=SC2034,SC2153  # CYCLE_DIR is read by the sourced watcher; STATE is set there
CYCLE_DIR=$(mktemp -d "${STATE}/cycle.XXXXXX")
DEST=""
BEFORE=""
SHA_NOW=""

one_thread() {
  # resolved outdated author body path [comments_has_next]
  local resolved=$1 outdated=$2 author=$3 body=$4 path=$5 comments_next=${6:-false}
  jq -nc --argjson r "$resolved" --argjson o "$outdated" --arg a "$author" --arg b "$body" --arg p "$path" --argjson cn "$comments_next" \
    '{isResolved:$r,isOutdated:$o,path:$p,comments:{pageInfo:{hasNextPage:$cn},nodes:[{author:{login:$a},body:$b,createdAt:"2026-12-10T00:00:00Z",path:$p}]}}'
}

write_threads() {
  # $1 hasNextPage true|false, then node JSON values
  local has=$1
  shift
  local nodes='[]'
  if [[ $# -gt 0 ]]; then
    nodes=$(printf '%s\n' "$@" | jq -s '.')
  fi
  jq -nc --argjson h "$has" --argjson n "$nodes" \
    '{data:{repository:{pullRequest:{reviewThreads:{pageInfo:{hasNextPage:$h,endCursor:null},nodes:$n}}}}}' \
    > "$GH_DIR/threads.json"
}

cr_review() {
  # state sha body [login]
  local state=$1 sha=$2 body=$3 login=${4:-coderabbitai[bot]}
  jq -nc --arg state "$state" --arg sha "$sha" --arg body "$body" --arg login "$login" \
    '{id:1,user:{login:$login},state:$state,commit_id:$sha,body:$body,submitted_at:"2026-12-10T00:00:00Z"}'
}

write_reviews() {
  if [[ $# -eq 0 ]]; then
    printf '%s\n' '[]' > "$GH_DIR/reviews.json"
    return 0
  fi
  printf '%s\n' "$@" | jq -s '.' > "$GH_DIR/reviews.json"
}

reset_io() {
  rm -f "$GH_DIR/threads.fail" "$GH_DIR/reviews.fail" "$GH_DIR/last-comment.txt"
  : > "$GH_LOG"
  write_threads false
  write_reviews
}

sha_for() { printf '%040x' "$1"; }

save_model() {
  local n=$1 verdict=$2 fix=${3:-[]} dismissed=${4:-[]} escalate=${5:-[]}
  local grok
  SHA_NOW=$(sha_for "$n")
  grok=$work/grok.json
  DEST=$(ir_result_file "$REPO" "$PR" "$SHA_NOW")
  jq -n --arg v "$verdict" --argjson fix "$fix" --argjson dismissed "$dismissed" --argjson escalate "$escalate" \
    '{structuredOutput:{verdict:$v,summary:"Model summary.",agreed_behaviour:"agreed",checks_ran:"checks",unasked_behaviour:"none",blast_radius:"blast",fix:$fix,dismissed:$dismissed,escalate:$escalate}}' \
    > "$grok"
  ir_save_result "$grok" "$DEST" "$SHA_NOW"
  BEFORE=$work/before.json
  cp "$DEST" "$BEFORE"
}

apply_guard() {
  : > "$GH_LOG"
  ir_apply_open_coderabbit "$REPO" "$PR" "$SHA_NOW" "$DEST" || fail "guard failed"
}

post_comment() {
  : > "$GH_DIR/last-comment.txt"
  ir_post_comment "$REPO" "$PR" "$SHA_NOW" || fail "post failed"
}

assert_verdict() {
  local want=$1 got
  got=$(jq -r '.verdict' "$DEST")
  [[ $got == "$want" ]] || fail "saved verdict [$got] want [$want]"
}

assert_unchanged() {
  cmp -s "$BEFORE" "$DEST" || fail "saved result changed"
}

assert_comment_matches() {
  local want comment
  want=$(jq -r '.verdict' "$DEST")
  comment=$(cat "$GH_DIR/last-comment.txt")
  [[ -n $comment ]] || fail "no comment posted"
  grep -F -q -- "**Independent review (after CodeRabbit): ${want}**" <<< "$comment" \
    || fail "comment verdict is not $want"
  printf '%s\n' "$comment" > "$work/comment.txt"
}

# $1 section header, $2 marker. The marker is on a list line of that section only.
assert_in_section() {
  local header=$1 marker=$2
  awk -v header="$header" -v marker="$marker" '
    $0 == header {on=1; next}
    on && ($0 == "Fix:" || $0 == "CodeRabbit findings not blocking:" || $0 == "Needs a person:") {on=0}
    on && index($0, marker) {hit=1}
    END {exit hit ? 0 : 1}
  ' "$work/comment.txt" || fail "[$marker] not under [$header]"
}

assert_once() {
  local marker=$1 n
  n=$(grep -oF -- "$marker" "$work/comment.txt" | wc -l)
  n=$((n))
  [[ $n -eq 1 ]] || fail "[$marker] appears $n times in the comment"
}

assert_no_thread_reply() {
  if grep -E -q 'pulls/[0-9]+/comments|addPullRequestReviewComment|in_reply_to' "$GH_LOG"; then
    fail "guard wrote into a CodeRabbit thread"
  fi
}

# --- open thread rewrites PASS ----------------------------------------------

tname="unresolved non-outdated thread rewrites PASS to FIX"
reset_io
write_threads false "$(one_thread false false 'coderabbitai[bot]' 'nit NIT-ONE' scripts/foo.sh)"
save_model 1 PASS
apply_guard
assert_no_thread_reply
post_comment
assert_verdict FIX
assert_comment_matches
assert_in_section "Fix:" "NIT-ONE"
assert_once "NIT-ONE"
if awk '$0 == "Needs a person:" {on=1} on && index($0, "NIT-ONE") {hit=1} END {exit hit ? 0 : 1}' "$work/comment.txt"; then
  fail "NIT-ONE also listed as escalate"
fi
pass

tname="outdated thread alone leaves PASS"
reset_io
write_threads false "$(one_thread false true 'coderabbitai[bot]' 'old OLD-NIT' scripts/foo.sh)"
save_model 2 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
assert_comment_matches
grep -F -q -- "OLD-NIT" "$work/comment.txt" && fail "outdated finding was posted"
pass

tname="resolved thread alone leaves PASS"
reset_io
write_threads false "$(one_thread true false 'coderabbitai[bot]' 'done DONE-NIT' scripts/foo.sh)"
save_model 3 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
assert_comment_matches
pass

tname="human thread alone leaves PASS"
reset_io
write_threads false "$(one_thread false false 'ada' 'human HUMAN-NIT' scripts/foo.sh)"
save_model 4 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
pass

tname="open thread is listed and the outdated one is not"
reset_io
write_threads false \
  "$(one_thread false true 'coderabbitai[bot]' 'old OLD-ONLY' scripts/foo.sh)" \
  "$(one_thread false false 'coderabbitai[bot]' 'nit OPEN-ONLY' scripts/foo.sh)"
save_model 5 PASS
apply_guard
post_comment
assert_verdict FIX
assert_comment_matches
assert_in_section "Fix:" "OPEN-ONLY"
assert_once "OPEN-ONLY"
grep -F -q -- "OLD-ONLY" "$work/comment.txt" && fail "outdated finding was posted beside an open one"
pass

tname="thread on a protected path escalates"
reset_io
write_threads false "$(one_thread false false 'coderabbitai[bot]' 'typo PROT-NIT' AGENTS.md)"
save_model 6 PASS
apply_guard
post_comment
assert_verdict ESCALATE
assert_comment_matches
assert_in_section "Needs a person:" "PROT-NIT"
assert_once "PROT-NIT"
pass

# --- reviews on this head ---------------------------------------------------

tname="COMMENTED review on this head rewrites PASS"
reset_io
write_reviews "$(cr_review COMMENTED "$(sha_for 7)" 'Description check warning DESC-ONE')"
save_model 7 PASS
apply_guard
post_comment
assert_verdict FIX
assert_comment_matches
assert_in_section "Fix:" "DESC-ONE"
assert_once "DESC-ONE"
pass

tname="CHANGES_REQUESTED review that needs a person escalates"
reset_io
write_reviews "$(cr_review CHANGES_REQUESTED "$(sha_for 8)" 'Remove the secret from the log SECRET-LEAK')"
save_model 8 PASS
apply_guard
post_comment
assert_verdict ESCALATE
assert_comment_matches
assert_in_section "Needs a person:" "SECRET-LEAK"
assert_once "SECRET-LEAK"
pass

tname="CHANGES_REQUESTED on an older commit leaves PASS"
reset_io
write_reviews "$(cr_review CHANGES_REQUESTED "$(sha_for 1)" 'stale request STALE-CR')"
save_model 9 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
assert_comment_matches
grep -F -q -- "STALE-CR" "$work/comment.txt" && fail "older review blocked PASS"
pass

tname="empty COMMENTED body leaves PASS"
reset_io
write_reviews "$(cr_review COMMENTED "$(sha_for 10)" '   ')"
save_model 10 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
pass

tname="APPROVED review with a body leaves PASS"
reset_io
write_reviews "$(cr_review APPROVED "$(sha_for 11)" 'Looks good APPROVED-BODY')"
save_model 11 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
pass

tname="a human COMMENTED review leaves PASS"
reset_io
write_reviews "$(cr_review COMMENTED "$(sha_for 12)" 'please rename HUMAN-REVIEW' 'ada')"
save_model 12 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
pass

tname="nit and a secret each get one disposition"
reset_io
write_threads false "$(one_thread false false 'coderabbitai[bot]' 'nit MIX-NIT' scripts/foo.sh)"
write_reviews "$(cr_review CHANGES_REQUESTED "$(sha_for 13)" 'This logs a secret MIX-SECRET')"
save_model 13 PASS
apply_guard
post_comment
assert_verdict ESCALATE
assert_comment_matches
assert_in_section "Fix:" "MIX-NIT"
assert_in_section "Needs a person:" "MIX-SECRET"
assert_once "MIX-NIT"
assert_once "MIX-SECRET"
pass

# --- model lists and the cap ------------------------------------------------

tname="model FIX and ESCALATE are unchanged"
reset_io
write_threads false "$(one_thread false false 'coderabbitai[bot]' 'nit SHOULD-NOT-MERGE' scripts/foo.sh)"
save_model 14 FIX '["Review: keep the model fix"]'
apply_guard
assert_unchanged
[[ ! -s $GH_LOG ]] || fail "FIX verdict read CodeRabbit"
post_comment
assert_verdict FIX
assert_comment_matches
grep -F -q -- "keep the model fix" "$work/comment.txt" || fail "model fix missing from comment"
grep -F -q -- "SHOULD-NOT-MERGE" "$work/comment.txt" && fail "guard added a finding to FIX"
save_model 15 ESCALATE '[]' '[]' '["Needs a person already."]'
apply_guard
assert_unchanged
[[ ! -s $GH_LOG ]] || fail "ESCALATE verdict read CodeRabbit"
post_comment
assert_verdict ESCALATE
assert_comment_matches
grep -F -q -- "Needs a person already." "$work/comment.txt" || fail "model escalate entry missing from comment"
pass

tname="model fix and dismissed entries stay, and sixteen findings are kept"
reset_io
items=()
i=0
for i in $(seq -w 1 16); do
  items+=("$(one_thread false false 'coderabbitai[bot]' "CR-ITEM-$i" scripts/foo.sh)")
done
write_threads false "${items[@]}"
save_model 16 PASS '["Review: keep this finding"]' '["style nit - not the open thread"]'
apply_guard
post_comment
assert_verdict FIX
assert_comment_matches
jq -e '(.fix | index("Review: keep this finding")) != null' "$DEST" >/dev/null \
  || fail "model fix entry was dropped"
jq -e '(.dismissed | index("style nit - not the open thread")) != null' "$DEST" >/dev/null \
  || fail "model dismissed entry was dropped"
[[ $(jq -r '.fix | length' "$DEST") -eq 17 ]] || fail "fix list length is $(jq -r '.fix | length' "$DEST"), want 17"
for i in $(seq -w 1 16); do
  grep -F -q -- "CR-ITEM-$i" "$work/comment.txt" || fail "comment dropped CR-ITEM-$i"
  jq -e --arg item "CR-ITEM-$i" 'any(.fix[]?; contains($item))' "$DEST" >/dev/null \
    || fail "saved fix dropped CR-ITEM-$i"
done
assert_in_section "CodeRabbit findings not blocking:" "style nit - not the open thread"
pass

# --- failed and incomplete reads fail closed --------------------------------

tname="a failed thread read refuses PASS"
reset_io
printf '%s\n' 'fail' > "$GH_DIR/threads.fail"
save_model 17 PASS
apply_guard
post_comment
assert_verdict ESCALATE
assert_comment_matches
assert_in_section "Needs a person:" "could not read reviews or threads"
pass

tname="a failed review read refuses PASS"
reset_io
printf '%s\n' 'fail' > "$GH_DIR/reviews.fail"
save_model 18 PASS
apply_guard
post_comment
assert_verdict ESCALATE
assert_comment_matches
assert_in_section "Needs a person:" "could not read reviews or threads"
pass

tname="an incomplete thread page refuses PASS"
reset_io
write_threads true "$(one_thread false true 'coderabbitai[bot]' 'old INCOMPLETE-OLD' scripts/foo.sh)"
save_model 19 PASS
apply_guard
post_comment
assert_verdict ESCALATE
assert_comment_matches
assert_in_section "Needs a person:" "review thread list was incomplete"
grep -F -q -- "INCOMPLETE-OLD" "$work/comment.txt" && fail "outdated thread was listed as a finding"
pass

tname="an outdated thread with another comment page still gives PASS"
reset_io
write_threads false "$(one_thread false true 'coderabbitai[bot]' 'old OUTDATED-PAGED' scripts/foo.sh true)"
save_model 21 PASS
apply_guard
assert_unchanged
assert_verdict PASS
pass

tname="a current thread with another comment page refuses PASS"
reset_io
write_threads false "$(one_thread false false 'coderabbitai[bot]' 'cur PAGED-CUR' scripts/foo.sh true)"
save_model 22 PASS
apply_guard
assert_verdict ESCALATE
pass

tname="a bot follow-up in one thread is listed once"
reset_io
two=$(one_thread false false 'coderabbitai[bot]' 'first FOLLOW-ONE' scripts/foo.sh \
  | jq -c '.comments.nodes += [{author:{login:"coderabbitai[bot]"},body:"again FOLLOW-TWO",createdAt:"2026-12-10T01:00:00Z",path:"scripts/foo.sh"}]')
write_threads false "$two"
save_model 23 PASS
apply_guard
post_comment
assert_comment_matches
assert_in_section "Fix:" "FOLLOW-ONE"
assert_once "FOLLOW-ONE"
grep -F -q -- "FOLLOW-TWO" "$work/comment.txt" && fail "follow-up listed as a second finding"
pass

tname="a failed guard leaves no readable PASS"
reset_io
save_model 24 PASS
ir_discard_unguarded_result "$DEST"
if [[ -s $DEST ]]; then
  [[ $(jq -r '.verdict' "$DEST") != PASS ]] || fail "PASS still readable"
fi
pass

tname="no open findings leaves PASS"
reset_io
save_model 20 PASS
apply_guard
post_comment
assert_unchanged
assert_verdict PASS
assert_comment_matches
pass

# --- the guard stays out of merge_gate and the fix cap ---------------------

tname="merge_gate, the dismiss path, and the 3-round cap are unchanged"
awk '
  /^merge_gate\(\)/ {p=1}
  p {print}
  p && /^\}/ {exit}
' "$src" | grep -q ir_apply_open_coderabbit && fail "merge_gate calls the CodeRabbit guard"
grep -F -q 'dismissing outdated CodeRabbit changes-requested review.' "$src" \
  || fail "outdated-review dismiss path changed"
awk '
  /^step_fix_fallback\(\)/ {p=1}
  p && /rounds >= 3/ {found=1}
  p && /^\}/ {exit}
  END {exit !found}
' "$src" || fail "fix-round cap is not still 3"
awk '
  /^step_independent_review\(\)/ {p=1}
  p && /ir_save_result / {s=NR}
  p && s && !a && /ir_apply_open_coderabbit / {a=NR}
  p && a && /ir_post_comment / {c=NR; exit}
  END {exit !(s && a && c && s < a && a < c)}
' "$src" || fail "guard is not between ir_save_result and ir_post_comment"
[[ $(wc -l < "$root/scripts/watcher/watch.new.sh") -le 10 ]] || fail "watch.new.sh is not a short wrapper"
# shellcheck disable=SC2016  # literal source line, not expansion
grep -F -q 'source "$here/watch.sh"' "$root/scripts/watcher/watch.new.sh" \
  || fail "watch.new.sh does not source watch.sh"
pass

tname="reviewer brief states the PASS rule and AGENTS.md does not"
phrase='Do not keep **PASS** while a CodeRabbit review thread on the current head is unresolved and not outdated'
grep -F -q -- "$phrase" "$root/agents/roles/reviewer.md" || fail "reviewer brief lacks the PASS rule"
grep -F -q -- "$phrase" "$root/AGENTS.md" && fail "AGENTS.md was edited"
pass

printf 'ok: all open CodeRabbit independent-review tests passed\n'
