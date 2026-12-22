#!/usr/bin/env bash
# Offline tests for the deterministic CHANGELOG-only conflict resolution (#705):
# scripts/changelog-merge.sh on files, and try_changelog_autoresolve in
# scripts/watcher/watch.sh against local git repos. No network, no model.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
helper="$here/changelog-merge.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }
pass() { printf 'ok: %s\n' "$*"; }

# merge NAME BASE PR MAIN: writes $work/NAME.out, returns the helper's status.
merge() {
  printf '%s' "$2" > "$work/$1.base"; printf '%s' "$3" > "$work/$1.pr"; printf '%s' "$4" > "$work/$1.main"
  "$helper" "$work/$1.base" "$work/$1.pr" "$work/$1.main" 2026-12-14 > "$work/$1.out" 2> "$work/$1.err"
}
expect() { # NAME EXPECTED
  printf '%s' "$2" > "$work/$1.want"
  cmp -s "$work/$1.want" "$work/$1.out" || { diff "$work/$1.want" "$work/$1.out" >&2 || true; fail "$1 output differs"; }
}

# 1. Dated-section repo: PR section goes on top, re-dated, main's kept.
base=$'# Changelog\n\n## 2026-12-10 (old)\n\n### Added\n\n- old (#1)\n'
pr=$'# Changelog\n\n## 2026-12-11 (mine)\n\n### Changed\n\n- mine (#2)\n\n## 2026-12-10 (old)\n\n### Added\n\n- old (#1)\n'
main=$'# Changelog\n\n## 2026-12-13 (theirs)\n\n### Fixed\n\n- theirs (#3)\n\n## 2026-12-10 (old)\n\n### Added\n\n- old (#1)\n'
merge dated "$base" "$pr" "$main" || { cat "$work/dated.err" >&2; fail "dated: refused"; }
expect dated $'# Changelog\n\n## 2026-12-14 (mine)\n\n### Changed\n\n- mine (#2)\n\n## 2026-12-13 (theirs)\n\n### Fixed\n\n- theirs (#3)\n\n## 2026-12-10 (old)\n\n### Added\n\n- old (#1)\n'
pass "dated-section repo: PR section re-dated and newest first"

# 2. Keep a Changelog repo: lines added under a heading land under main's.
base=$'# Changelog\n\n## [Unreleased]\n\n### Added\n\n- a\n\n## [1.0.0] - 2026-01-01\n\n- x\n'
pr=$'# Changelog\n\n## [Unreleased]\n\n### Added\n\n- a\n- mine\n\n### Fixed\n\n- mine fix\n\n## [1.0.0] - 2026-01-01\n\n- x\n'
main=$'# Changelog\n\n## [Unreleased]\n\n### Added\n\n- a\n- theirs\n\n## [1.0.0] - 2026-01-01\n\n- x\n'
merge kac "$base" "$pr" "$main" || fail "kac: refused"
expect kac $'# Changelog\n\n## [Unreleased]\n\n### Added\n\n- a\n- theirs\n- mine\n\n### Fixed\n\n- mine fix\n\n## [1.0.0] - 2026-01-01\n\n- x\n'
pass "Keep a Changelog repo: lines merged into the matching section"

# 3. Bare section for today exists: PR subsections merge into it.
base=$'# Changelog\n\n## 2026-12-10\n\n### Added\n\n- old\n'
pr=$'# Changelog\n\n## 2026-12-12\n\n### Added\n\n- mine\n\n### Fixed\n\n- mine fix\n\n## 2026-12-10\n\n### Added\n\n- old\n'
main=$'# Changelog\n\n## 2026-12-14\n\n### Added\n\n- theirs\n\n## 2026-12-10\n\n### Added\n\n- old\n'
merge today "$base" "$pr" "$main" || fail "today: refused"
expect today $'# Changelog\n\n## 2026-12-14\n\n### Added\n\n- theirs\n- mine\n\n### Fixed\n\n- mine fix\n\n## 2026-12-10\n\n### Added\n\n- old\n'
pass "existing bare section for today: subsections merged"

# 4. Refusals: rewritten line, removed line, heading missing on main, no additions.
merge rewrite "$base" $'# Changelog\n\n## 2026-12-10\n\n### Added\n\n- OLD changed\n' "$main" && fail "rewrite not refused"
[[ ! -s $work/rewrite.out ]] || fail "rewrite printed output"
merge removed "$base" $'# Changelog\n\n## 2026-12-10\n\n### Added\n' "$main" && fail "removal not refused"
merge nohead $'# C\n\n## [Unreleased]\n\n- a\n' $'# C\n\n## [Unreleased]\n\n- a\n- b\n' $'# C\n\n## [1.0]\n\n- a\n' && fail "missing heading not refused"
merge noadd "$base" "$base" "$main" && fail "no additions not refused"
pass "refusals: changed, removed, unplaceable, empty"

# 5. Integration: try_changelog_autoresolve with real local git repos.
export FACTORY_WATCH_ROOT="$work/root" FACTORY_HOME_REPO=acme/proj FACTORY_REPOS="acme/proj"
export FACTORY_BUDGET_FILE="$work/budget.json" FACTORY_LEDGER_FILE="$work/ledger.csv"
STATE="$FACTORY_WATCH_ROOT/state"; WORK="$FACTORY_WATCH_ROOT/work"
mkdir -p "$STATE" "$WORK"
g() { git -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
mkrepo() { # NAME: origin with main + base changelog
  rm -rf "$work/o" "$WORK/proj"
  git init -q --bare -b main "$work/o"
  git clone -q "$work/o" "$work/seed" 2>/dev/null
  ( cd "$work/seed"; g checkout -q -b main
    printf '%s' "$base0" > CHANGELOG.md; echo 1 > a.txt; g add -A; g commit -q -m base; g push -q origin main )
  git clone -q "$work/o" "$WORK/proj"
  rm -rf "$work/seed"
}
step() { ( cd "$work/s2" && "$@" ); }
branch_from() { # edit script on branch factory/1-x and on main
  git clone -q "$work/o" "$work/s2"
  ( cd "$work/s2"; g checkout -q -b factory/1-x
    printf '%s' "$pr0" > CHANGELOG.md; [[ -z ${pr_extra:-} ]] || echo p > "$pr_extra"; g add -A; g commit -q -m pr; g push -q origin factory/1-x
    g checkout -q main; printf '%s' "$main0" > CHANGELOG.md; [[ -z ${main_extra:-} ]] || echo m > "$main_extra"; g add -A; g commit -q -m main; g push -q origin main )
  rm -rf "$work/s2"
}
run_resolve() {
  ( set +e
    # shellcheck disable=SC1091,SC2034
    source "$here/watcher/watch.sh"; DRY=0; DID_MUTATE=0; : "$DRY" "$DID_MUTATE"
    try_changelog_autoresolve acme/proj 1 factory/1-x deadbeef cafebabe; echo $? > "$work/rc" ) > "$work/run.log" 2>&1
  cat "$work/rc"
}

base0=$'# Changelog\n\n## 2026-12-10 (old)\n\n### Added\n\n- old\n'
pr0=$'# Changelog\n\n## 2026-12-11 (mine)\n\n### Added\n\n- mine\n\n## 2026-12-10 (old)\n\n### Added\n\n- old\n'
main0=$'# Changelog\n\n## 2026-12-13 (theirs)\n\n### Added\n\n- theirs\n\n## 2026-12-10 (old)\n\n### Added\n\n- old\n'
mkrepo; pr_extra="" main_extra="" branch_from
[[ $(run_resolve) == 0 ]] || { cat "$work/run.log" >&2; fail "integration: not resolved"; }
git -C "$work/o" show factory/1-x:CHANGELOG.md > "$work/pushed"
today=$(TZ=Europe/London date +%F)
grep -qx "## ${today} (mine)" "$work/pushed" || fail "integration: PR section not re-dated to today"
grep -q -- '- theirs' "$work/pushed" || fail "integration: main entry lost"
[[ $(grep -n '^## ' "$work/pushed" | head -1) == *"${today} (mine)"* ]] || fail "integration: not newest first"
[[ $(git -C "$work/o" rev-list --parents -n1 factory/1-x | wc -w) == 3 ]] || fail "integration: head is not a merge commit"
pass "integration: bot merge commit pushed with both entries"

# 6. Integration refusals: another file conflicts too; PR rewrites a line.
pr_extra=a.txt main_extra=a.txt
mkrepo; branch_from
before=$(git -C "$work/o" rev-parse factory/1-x)
[[ $(run_resolve) == 1 ]] || fail "other-file conflict not refused"
[[ $(git -C "$work/o" rev-parse factory/1-x) == "$before" ]] || fail "other-file conflict pushed"
pass "refusal: conflict beyond CHANGELOG.md leaves the branch untouched"

pr_extra="" main_extra=""
pr0=$'# Changelog\n\n## 2026-12-10 (old)\n\n### Added\n\n- old edited\n'
mkrepo; branch_from
before=$(git -C "$work/o" rev-parse factory/1-x)
[[ $(run_resolve) == 1 ]] || fail "rewrite conflict not refused"
[[ $(git -C "$work/o" rev-parse factory/1-x) == "$before" ]] || fail "rewrite conflict pushed"
pass "refusal: rewritten CHANGELOG line leaves the branch untouched"
