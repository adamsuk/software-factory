#!/usr/bin/env bash
# Offline tests for scripts/dependabot-pin.sh (#692). A fake gh is first
# on PATH and the repo is a throwaway local git repo. No network.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
helper="$here/dependabot-pin.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

OLD=1111111111111111111111111111111111111111
NEW=2222222222222222222222222222222222222222
TAGOBJ=3333333333333333333333333333333333333333
mkdir -p "$work/bin"
cat > "$work/bin/gh" <<'ENDGH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$GH_LOG"
case "$1 $2" in
  "pr checks") cat "$CHECKS_FILE" ;;
  "pr diff") cat "$DIFF_FILE" ;;
  "api repos/acme/act/git/ref/tags/v2.0.0")
    printf '{"object":{"type":"%s","sha":"%s"}}\n' "$REF_TYPE" "$REF_SHA" ;;
  "api repos/acme/act/git/tags/3333333333333333333333333333333333333333")
    printf '{"object":{"type":"commit","sha":"%s"}}\n' "$TAG_TARGET" ;;
  *) exit 1 ;;
esac
ENDGH
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" GH_LOG="$work/gh.log"
export CHECKS_FILE="$work/checks" DIFF_FILE="$work/diff"

mkrepo() {
  rm -rf "$work/repo"
  git init -q "$work/repo"
  git -C "$work/repo" config user.name t
  git -C "$work/repo" config user.email t@example.com
  mkdir -p "$work/repo/.github/workflows" "$work/repo/scripts"
  printf 'jobs:\n  a:\n    steps:\n      - uses: acme/act@%s # v2.0.0\n' "$NEW" > "$work/repo/.github/workflows/ci.yml"
  printf 'pin=%s\nexpect ok\n' "$OLD" > "$work/repo/scripts/test-act.sh"
  git -C "$work/repo" add -A
  git -C "$work/repo" commit -q -m init
}
mkdiff() {
  cat > "$DIFF_FILE" <<ENDDIFF
diff --git a/.github/workflows/ci.yml b/.github/workflows/ci.yml
--- a/.github/workflows/ci.yml
+++ b/.github/workflows/ci.yml
@@ -3 +3 @@
-      - uses: acme/act@$OLD # v1.0.0
+      - uses: acme/act@$NEW # v2.0.0
ENDDIFF
}
one_fail() { printf 'tests\tfail\t1m\turl\nlint\tpass\t1s\turl\n' > "$CHECKS_FILE"; }
run() { FACTORY_PIN_AUTHOR='software-factory-line[bot]' bash "$helper" acme/software-factory 7 "$work/repo" 2>"$work/err"; }

# 1. Matching pin: fixed, one commit, only the pin line changed, bot author.
mkrepo; mkdiff; one_fail
REF_TYPE=tag REF_SHA=$TAGOBJ TAG_TARGET=$NEW; export REF_TYPE REF_SHA TAG_TARGET
head0=$(git -C "$work/repo" rev-parse HEAD)
rc=0; run || rc=$?
[[ $rc == 0 ]] || fail "matching pin: rc=$rc: $(cat "$work/err")"
[[ $(git -C "$work/repo" rev-list --count "$head0"..HEAD) == 1 ]] || fail "expected one commit"
[[ $(git -C "$work/repo" diff --name-only "$head0" HEAD) == scripts/test-act.sh ]] || fail "wrong files changed"
[[ $(git -C "$work/repo" diff --numstat "$head0" HEAD | cut -f1,2) == $'1\t1' ]] || fail "more than one line changed"
grep -q "^pin=$NEW\$" "$work/repo/scripts/test-act.sh" || fail "pin not updated"
grep -q '^expect ok$' "$work/repo/scripts/test-act.sh" || fail "other line changed"
[[ $(git -C "$work/repo" log -1 --format=%an) == 'software-factory-line[bot]' ]] || fail "author not bot"
grep -q 'api repos/acme/act/git/ref/tags/v2.0.0' "$GH_LOG" || fail "tag was not checked through the API"
printf 'ok: matching pin updated after tag check\n'

# 2. Lightweight tag pointing at the new commit also verifies.
mkrepo; REF_TYPE=commit REF_SHA=$NEW
rc=0; run || rc=$?
[[ $rc == 0 ]] || fail "lightweight tag: rc=$rc"
printf 'ok: lightweight tag accepted\n'

# 3. Tag/SHA mismatch: nothing changed, exit 4.
mkrepo; REF_TYPE=tag REF_SHA=$TAGOBJ TAG_TARGET=4444444444444444444444444444444444444444
head0=$(git -C "$work/repo" rev-parse HEAD)
rc=0; run || rc=$?
[[ $rc == 4 ]] || fail "mismatch: rc=$rc"
[[ $(git -C "$work/repo" rev-parse HEAD) == "$head0" && -z $(git -C "$work/repo" status --porcelain) ]] || fail "mismatch changed the tree"
printf 'ok: tag/SHA mismatch changes nothing\n'

# 4. Unrelated failures: two failing checks, no pin in tree, no version comment.
REF_TYPE=tag REF_SHA=$TAGOBJ TAG_TARGET=$NEW
mkrepo; printf 'tests\tfail\t1m\turl\nlint\tfail\t1s\turl\n' > "$CHECKS_FILE"
rc=0; run || rc=$?; [[ $rc == 3 ]] || fail "two failures: rc=$rc"
one_fail; mkrepo; printf 'pin=%s\n' "$NEW" > "$work/repo/scripts/test-act.sh"; git -C "$work/repo" commit -qam other
rc=0; run || rc=$?; [[ $rc == 3 ]] || fail "no pin in tree: rc=$rc"
mkrepo; sed -i 's/ # v2.0.0$//' "$DIFF_FILE"
rc=0; run || rc=$?; [[ $rc == 3 ]] || fail "no version comment: rc=$rc"
mkdiff
printf 'ok: unrelated failures are left alone\n'

# 5. Old SHA pinned outside a test or baseline file: left alone.
mkrepo; printf 'old %s\n' "$OLD" > "$work/repo/README.md"; git -C "$work/repo" add -A; git -C "$work/repo" commit -qm doc
head0=$(git -C "$work/repo" rev-parse HEAD)
rc=0; run || rc=$?; [[ $rc == 3 ]] || fail "doc pin: rc=$rc"
[[ $(git -C "$work/repo" rev-parse HEAD) == "$head0" ]] || fail "doc pin changed history"
grep -q "$OLD" "$work/repo/scripts/test-act.sh" || fail "doc pin edited a test file"
printf 'ok: pin outside test or baseline files is left alone\n'
