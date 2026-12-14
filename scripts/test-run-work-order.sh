#!/usr/bin/env bash
# Behaviour tests for scripts/run-work-order.sh. The CI lint job shellchecks
# this file; run it with bash to exercise setup and the squashed commit.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Private HOME before any factory script runs, so this suite never opens
# the host's real secrets directory or a real key. Drop ambient secret names too,
# without printing their values.
HOME=$(mktemp -d)
export HOME
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN \
  FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE \
  FACTORY_GH_APP_ENV_FILE FACTORY_GH_APP_PRIVATE_KEY \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_SECURITY_TOKEN \
  GOOGLE_APPLICATION_CREDENTIALS CLOUDSDK_AUTH_ACCESS_TOKEN AZURE_CLIENT_SECRET
# shellcheck source=scripts/run-work-order.sh
source "$here/run-work-order.sh"

ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT" "$HOME"' EXIT
ORIG_PATH=$PATH
MOCK_BIN=$ROOT/mockbin
mkdir -p "$MOCK_BIN"
PYTHON_LOG=$ROOT/python.log
NODE_LOG=$ROOT/node.log
PIP_LOG=$ROOT/pip.log
export PYTHON_LOG NODE_LOG PIP_LOG
: > "$PYTHON_LOG"
: > "$NODE_LOG"
: > "$PIP_LOG"

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
assert_eq() { [[ "$1" == "$2" ]] || fail "expected [$2] got [$1]"; }

new_repo() {
  mkdir -p "$1"
  git -C "$1" init -q -b main
  git -C "$1" config user.name Test
  git -C "$1" config user.email test@example.com
  git -C "$1" config commit.gpgsign false
}

reset_logs() {
  : > "$PYTHON_LOG"
  : > "$NODE_LOG"
  : > "$PIP_LOG"
  unset PIP_FAIL_SUBSTR PIP_PROVIDE PIP_TOUCH NODE_TOUCH || true
}

# --- pure helpers -----------------------------------------------------------

tname="yaml"
expect_yaml() {
  local got
  got=$(printf '%s\n' "$2" | agents_setup_from_yaml)
  assert_eq "$got" "$1"
}

expect_yaml "echo hello" "agents:
  setup_command: echo hello"

expect_yaml "echo # hi" "agents:
  setup_command: \"echo # hi\""

expect_yaml "echo hello" "agents:
  setup_command: echo hello # note"

expect_yaml "pip install -e .[dev]" "agents:
  setup_command: 'pip install -e .[dev]'"

expect_yaml "echo yes" "agents:
  setup_command: \"echo yes\"  # comment"

expect_yaml "" "setup_command: echo no
other:
  setup_command: echo also no"

expect_yaml "" "agents:
  extra:
    setup_command: echo nested"

expect_yaml "echo direct" "agents:
  extra:
    setup_command: echo nested
  setup_command: echo direct"

expect_yaml "echo yes" "# file
agents: # roles
  merge: true

  # comment
  setup_command: echo yes
skip:
  setup_command: echo no"

expect_yaml "echo deep" "agents:
    setup_command: echo deep"

expect_yaml "" "agents:
  merge: true"

expect_yaml "" "agents:
  setup_command:"

expect_yaml "echo yes" "setup_command: echo no
agents:
  setup_command: echo yes"

tname="tool-words"
assert_tool() {
  if tool_named "$1" "$2"; then
    [[ "$3" == yes ]] || fail "unexpected match: $2 in [$1]"
  else
    [[ "$3" == no ]] || fail "missed $2 in [$1]"
  fi
}
assert_tool "pytest -q" pytest yes
assert_tool "pytest -q" ruff no
assert_tool "notpytest" pytest no
assert_tool "pytest_cov" pytest no
assert_tool "ruff check . && pytest -q" ruff yes
assert_tool "ruff check . && pytest -q" pytest yes
assert_tool "python -m pytest" pytest yes
assert_tool "mypy." mypy yes
assert_tool "blacken" black no
assert_tool "flake8 src" flake8 yes
assert_tool "" pytest no

tname="python-project-detect"
proj=$ROOT/detect
mkdir -p "$proj/nested"
cd "$proj"
if python_project; then fail "empty dir looked like python"; fi
printf 'x\n' > nested/requirements.txt
if python_project; then fail "nested requirements.txt counted"; fi
printf 'x\n' > requirements-dev.txt
python_project || fail "requirements-dev.txt not detected"
rm requirements-dev.txt
printf 'x\n' > setup.py
python_project || fail "setup.py not detected"
rm setup.py
printf 'x\n' > pyproject.toml
python_project || fail "pyproject.toml not detected"
cd "$ROOT"

tname="work-order-field"
order=$ROOT/order.md
cat > "$order" << 'EOF'
---
repo: acme/widgets
setup_command: "pip install -e '.[dev]'" # comment
---
setup_command: echo hacked
EOF
assert_eq "$(field setup_command)" "pip install -e '.[dev]'"

cat > "$order" << 'EOF'
---
repo: acme/widgets
setup_command: 'python -m venv "/tmp/test venv"' # comment
---
EOF
assert_eq "$(field setup_command)" 'python -m venv "/tmp/test venv"'

cat > "$order" << 'EOF'
---
repo: acme/widgets
setup_command:
---
EOF
assert_eq "$(field setup_command)" ""

# --- commit squashing -------------------------------------------------------

tname="commit-preserves-start"
repo=$ROOT/commits
new_repo "$repo"
cd "$repo"
printf 'base\n' > README
git add README
git commit -q -m base
printf 'old\n' > old.txt
git add old.txt
git commit -q -m "previous attempt"
start=$(git rev-parse HEAD)
start_subject=$(git log -1 --format=%s)
title="feat: prepare things"
issue=34
printf 'mid\n' > README
git add README
git commit -q -m "grok one"
printf 'new\n' > new.txt
git add new.txt
git commit -q -m "grok two"
printf 'final\n' > README
printf 'extra\n' > extra.txt
finish_commit
assert_eq "$(git rev-parse HEAD^)" "$start"
assert_eq "$(git rev-parse "$start")" "$start"
assert_eq "$(git log -1 --format=%s "$start")" "$start_subject"
assert_eq "$(git rev-list --count "$start"..HEAD)" "1"
assert_eq "$(git log -1 --format=%s)" "feat: prepare things (#34)"
assert_eq "$(git rev-list --count HEAD)" "3"
assert_eq "$(git show HEAD:README)" "final"
assert_eq "$(git show HEAD:old.txt)" "old"
assert_eq "$(git show HEAD:new.txt)" "new"
assert_eq "$(git show HEAD:extra.txt)" "extra"
if git log --format=%s | grep -q "grok one"; then
  fail "grok commit message survived the squash"
fi

tname="commit-dirty-only"
repo=$ROOT/dirty-only
new_repo "$repo"
cd "$repo"
printf 'v1\n' > f.txt
git add f.txt
git commit -q -m base
start=$(git rev-parse HEAD)
title="fix: tidy"
issue=34
printf 'v2\n' > f.txt
finish_commit
assert_eq "$(git rev-parse HEAD^)" "$start"
assert_eq "$(git log -1 --format=%s)" "fix: tidy (#34)"
assert_eq "$(git show HEAD:f.txt)" "v2"
assert_eq "$(git rev-list --count "$start"..HEAD)" "1"

tname="commit-no-change"
repo=$ROOT/no-change
new_repo "$repo"
cd "$repo"
git commit -q --allow-empty -m base
start=$(git rev-parse HEAD)
before=$start
title="feat: nothing"
issue=7
code=0
( finish_commit ) > /dev/null 2>&1 || code=$?
assert_eq "$code" "3"
assert_eq "$(git rev-parse HEAD)" "$before"

tname="commit-net-zero"
repo=$ROOT/net-zero
new_repo "$repo"
cd "$repo"
git commit -q --allow-empty -m base
start=$(git rev-parse HEAD)
printf 'x\n' > f.txt
git add f.txt
git commit -q -m "grok add"
git rm -q f.txt
git commit -q -m "grok revert"
title="feat: nothing"
issue=7
code=0
( finish_commit ) > /dev/null 2>&1 || code=$?
assert_eq "$code" "3"
assert_eq "$(git rev-parse HEAD)" "$start"
if git cat-file -e "HEAD:f.txt" 2> /dev/null; then
  fail "reverted file still in the tree"
fi

# --- environment setup ------------------------------------------------------

# Non-venv python3 (reading pyproject.toml) is the real interpreter.
REAL_PYTHON=$(command -v python3)
export REAL_PYTHON
cat > "$MOCK_BIN/python3" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "python3 $*" >> "${PYTHON_LOG:?}"
if [[ "${1:-}" == "-c" ]]; then
  exec "${REAL_PYTHON:?}" "$@"
fi
if [[ "${1:-}" != "-m" || "${2:-}" != "venv" ]]; then
  echo "unexpected python3: $*" >&2
  exit 1
fi
dest="${3:?}"
mkdir -p "$dest/bin"
cat > "$dest/bin/pip" << 'PIP'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${PIP_LOG:?}"
if [[ -n "${PIP_TOUCH:-}" ]]; then
  printf 'touched\n' >> "$PIP_TOUCH"
fi
if [[ -n "${PIP_FAIL_SUBSTR:-}" && "$*" == *"$PIP_FAIL_SUBSTR"* ]]; then
  exit 1
fi
if [[ -n "${PIP_PROVIDE:-}" ]]; then
  printf '%s\n' '#!/bin/sh' > "$(dirname "$0")/${PIP_PROVIDE}"
  chmod +x "$(dirname "$0")/${PIP_PROVIDE}"
fi
for arg in "$@"; do
  case "$arg" in
    pytest|ruff|mypy|black|flake8)
      printf '%s\n' '#!/bin/sh' > "$(dirname "$0")/$arg"
      chmod +x "$(dirname "$0")/$arg"
      ;;
  esac
done
PIP
chmod +x "$dest/bin/pip"
EOF
chmod +x "$MOCK_BIN/python3"

install_node_mock() {
  local name=$1
  cat > "$MOCK_BIN/$name" << EOF
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$name \$*" >> "\${NODE_LOG:?}"
if [[ -n "\${NODE_TOUCH:-}" ]]; then
  printf 'touched\n' >> "\${NODE_TOUCH}"
fi
if [[ "\${NODE_FAIL:-}" == "$name" ]]; then
  exit 1
fi
mkdir -p node_modules/.bin
EOF
  chmod +x "$MOCK_BIN/$name"
}
install_node_mock pnpm
install_node_mock yarn
install_node_mock npm

blank_order() {
  order=$1/order.md
  printf '%s\n' '---' 'repo: acme/widgets' '---' > "$order"
}

enter_project() {
  local d=$1
  new_repo "$d"
  cd "$d"
  blank_order "$d"
  base=main
  dir=$d
  tests="pytest -q"
  reset_logs
  PATH="$MOCK_BIN:$ORIG_PATH"
}

run_fail() {
  local want=$1
  shift
  local code=0 out
  out=$("$@" 2>&1) || code=$?
  assert_eq "$code" "$want"
  captured=$out
}

tname="setup-none"
enter_project "$ROOT/none"
prepare_env > "$ROOT/none.out"
assert_eq "$(cat "$ROOT/none.out")" "run-work-order: setup: none"
assert_eq "$PATH" "$MOCK_BIN:$ORIG_PATH"
[[ ! -e "$dir.venv" ]] || fail "venv created for an empty repo"
assert_eq "$(cat "$PYTHON_LOG")" ""
assert_eq "$(cat "$NODE_LOG")" ""
check_setup_tree

tname="setup-command-wins"
enter_project "$ROOT/wins"
marker=$ROOT/wins-marker
printf '%s\n' '---' "setup_command: touch $marker" '---' > "$order"
printf 'x\n' > pyproject.toml
printf '{}\n' > package.json
printf 'agents:\n  setup_command: touch %s\n' "$ROOT/wins-from-yml" > .github-nope
prepare_env > "$ROOT/wins.out"
assert_eq "$(cat "$ROOT/wins.out")" "run-work-order: setup: setup_command"
[[ -f "$marker" ]] || fail "work order setup_command did not run"
[[ ! -e "$dir.venv" ]] || fail "python setup ran as well"
assert_eq "$(cat "$NODE_LOG")" ""

tname="setup-command-fails"
enter_project "$ROOT/setup-fail"
printf '%s\n' '---' 'setup_command: exit 4' '---' > "$order"
run_fail 6 prepare_env
[[ "$captured" == *"setup: setup_command"* ]] || fail "missing setup line: $captured"
[[ "$captured" == *"setup failed"* ]] || fail "missing setup failed: $captured"

tname="setup-command-exit-trap-keeps-env"
enter_project "$ROOT/setup-trap"
# A setup EXIT trap must not drop exports that test_command needs.
printf '%s\n' '---' 'setup_command: trap "true" EXIT; export SOMEVAR=from-setup' '---' > "$order"
# shellcheck disable=SC2016 # expanded by test_command, not this script
tests='printf %s "$SOMEVAR"'
prepare_env > "$ROOT/setup-trap.out"
assert_eq "$(cat "$ROOT/setup-trap.out")" "run-work-order: setup: setup_command"
[[ ${#setup_env[@]} -gt 0 ]] || fail "setup snapshot missing"
got=$(env -i "${setup_env[@]}" bash -c "$tests") || fail "test_command failed"
assert_eq "$got" "from-setup"

tname="agents-setup-from-base"
enter_project "$ROOT/from-base"
mkdir -p .github
marker=$ROOT/from-base-marker
printf 'agents:\n  merge: true\n  setup_command: touch %s\n' "$marker" > .github/factory.yml
git add .github/factory.yml
git commit -q -m base
git update-ref refs/remotes/origin/main HEAD
printf 'agents:\n  setup_command: touch %s\n' "$ROOT/from-worktree" > .github/factory.yml
prepare_env > "$ROOT/from-base.out"
assert_eq "$(cat "$ROOT/from-base.out")" "run-work-order: setup: agents.setup_command"
[[ -f "$marker" ]] || fail "agents.setup_command did not run"
[[ ! -e "$ROOT/from-worktree" ]] || fail "working tree factory.yml was used"

tname="python-venv"
enter_project "$ROOT/py"
cat > pyproject.toml << 'EOF'
[project]
name = "demo"

[project.optional-dependencies]
dev = ["pytest"]
EOF
printf 'pytest\n' > requirements.txt
printf 'ruff\n' > requirements-dev.txt
tests="ruff check . && pytest -q"
PIP_PROVIDE=pytest
export PIP_PROVIDE
prepare_env > "$ROOT/py.out"
assert_eq "$(cat "$ROOT/py.out")" "run-work-order: setup: python venv"
[[ "$PATH" == "$dir.venv/bin:"* ]] || fail "venv bin is not first on PATH"
[[ -x "$dir.venv/bin/pip" ]] || fail "venv pip missing"
[[ ! -d "$dir/.venv" ]] || fail "venv was created inside the clone"
[[ "$dir.venv" != "$dir/"* ]] || fail "venv path is inside the clone"
assert_eq "$(sed -n '1p' "$PIP_LOG")" "install -e .[dev]"
if grep -Fxq 'install -e .[test]' "$PIP_LOG"; then
  fail "kept trying extras after .[dev] succeeded"
fi
grep -Fxq 'install -r requirements.txt' "$PIP_LOG" || fail "requirements.txt not installed"
grep -Fxq 'install -r requirements-dev.txt' "$PIP_LOG" || fail "requirements-dev.txt not installed"
if grep -Fxq 'install pytest' "$PIP_LOG"; then
  fail "pytest reinstalled though the venv already had it"
fi
grep -Fxq 'install ruff' "$PIP_LOG" || fail "ruff from test_command was not installed"
if grep -Fxq 'install mypy' "$PIP_LOG" || grep -Fxq 'install black' "$PIP_LOG" || grep -Fxq 'install flake8' "$PIP_LOG"; then
  fail "installed a tool that test_command did not name"
fi
assert_eq "$(cat "$NODE_LOG")" ""
check_setup_tree

tname="python-extra-test"
enter_project "$ROOT/py-test-only"
# Only test is a pip extra. A poetry dev group must not add dev.
cat > pyproject.toml << 'EOF'
[project]
name = "demo"

[project.optional-dependencies]
test = ["pytest"]

[tool.poetry.group.dev.dependencies]
ruff = "*"
EOF
prepare_env > "$ROOT/py-test-only.out"
assert_eq "$(cat "$ROOT/py-test-only.out")" "run-work-order: setup: python venv"
assert_eq "$(sed -n '1p' "$PIP_LOG")" "install -e .[test]"

tname="python-extra-both"
enter_project "$ROOT/py-both-extras"
# test is listed first; the install spec stays dev then test.
cat > pyproject.toml << 'EOF'
[project]
name = "demo"

[project.optional-dependencies]
test = ["pytest"]
dev = ["ruff"]
EOF
prepare_env > "$ROOT/py-both-extras.out"
assert_eq "$(cat "$ROOT/py-both-extras.out")" "run-work-order: setup: python venv"
assert_eq "$(sed -n '1p' "$PIP_LOG")" "install -e .[dev,test]"

tname="python-extra-none"
enter_project "$ROOT/py-no-extras"
# No dev or test extra. Other extras are not installed.
cat > pyproject.toml << 'EOF'
[project]
name = "demo"

[project.optional-dependencies]
docs = ["sphinx"]
EOF
prepare_env > "$ROOT/py-no-extras.out"
assert_eq "$(cat "$ROOT/py-no-extras.out")" "run-work-order: setup: python venv"
assert_eq "$(sed -n '1p' "$PIP_LOG")" "install -e ."

tname="python-setup-py"
enter_project "$ROOT/py-setup-py"
printf 'x\n' > setup.py
prepare_env > "$ROOT/py-setup-py.out"
assert_eq "$(cat "$ROOT/py-setup-py.out")" "run-work-order: setup: python venv"
assert_eq "$(sed -n '1p' "$PIP_LOG")" "install -e ."

tname="python-bad-pyproject"
enter_project "$ROOT/py-bad-toml"
printf 'not = [[' > pyproject.toml
prepare_env > "$ROOT/py-bad-toml.out"
assert_eq "$(cat "$ROOT/py-bad-toml.out")" "run-work-order: setup: python venv"
assert_eq "$(sed -n '1p' "$PIP_LOG")" "install -e ."

tname="python-editable-all-fail"
enter_project "$ROOT/py-fail"
printf '[project]\nname = "demo"\n' > pyproject.toml
printf 'pytest\n' > requirements.txt
PIP_FAIL_SUBSTR='install -e'
export PIP_FAIL_SUBSTR
run_fail 6 prepare_env
[[ "$captured" == *"setup: python venv"* ]] || fail "missing python line: $captured"
[[ "$captured" == *"setup failed"* ]] || fail "missing setup failed: $captured"
if grep -q 'install -r' "$PIP_LOG"; then
  fail "continued to requirements after the project install failed"
fi

tname="python-requirements-only"
enter_project "$ROOT/reqs"
printf 'pytest\n' > requirements.txt
tests="pytest -q"
prepare_env > "$ROOT/reqs.out"
assert_eq "$(cat "$ROOT/reqs.out")" "run-work-order: setup: python venv"
if grep -q 'install -e' "$PIP_LOG"; then
  fail "editable install without pyproject.toml or setup.py"
fi
grep -Fxq 'install -r requirements.txt' "$PIP_LOG" || fail "requirements.txt not installed"
grep -Fxq 'install pytest' "$PIP_LOG" || fail "pytest not installed"

tname="python-and-node-prefers-python"
enter_project "$ROOT/both"
printf '[project]\nname = "demo"\n' > pyproject.toml
printf '{}\n' > package.json
printf 'lock\n' > package-lock.json
tests="pytest -q"
prepare_env > "$ROOT/both.out"
assert_eq "$(cat "$ROOT/both.out")" "run-work-order: setup: python venv"
assert_eq "$(cat "$NODE_LOG")" ""

tname="python-dirties-tracked"
enter_project "$ROOT/py-dirty"
printf '[project]\nname = "demo"\n' > pyproject.toml
git add pyproject.toml
git commit -q -m init
PIP_TOUCH=$ROOT/py-dirty/pyproject.toml
export PIP_TOUCH
prepare_env > "$ROOT/py-dirty.out"
run_fail 4 check_setup_tree
[[ "$captured" == *"pyproject.toml"* ]] || fail "did not name the dirty file: $captured"

tname="node-managers"
node_case() {
  local label=$1 seed=$2 expect_line=$3 expect_tool=$4
  tname=$label
  local d=$ROOT/$label
  enter_project "$d"
  printf '{}\n' > package.json
  if [[ -n "$seed" ]]; then
    printf 'lock\n' > "$seed"
  fi
  git add -A
  git commit -q -m init
  prepare_env > "$d.out"
  assert_eq "$(cat "$d.out")" "run-work-order: setup: node $expect_tool"
  assert_eq "$(cat "$NODE_LOG")" "$expect_line"
  [[ "$PATH" == "$d/node_modules/.bin:"* ]] || fail "node_modules/.bin is not first on PATH"
  check_setup_tree
  [[ ! -e "$d.venv" ]] || fail "python venv created for a node repo"
}
node_case node-npm "" "npm install --no-package-lock" npm
node_case node-ci package-lock.json "npm ci" npm
node_case node-shrink npm-shrinkwrap.json "npm ci" npm
node_case node-yarn yarn.lock "yarn install --frozen-lockfile" yarn
node_case node-pnpm pnpm-lock.yaml "pnpm install --frozen-lockfile" pnpm

tname="node-pnpm-wins"
enter_project "$ROOT/node-both-locks"
printf '{}\n' > package.json
printf 'lock\n' > package-lock.json
printf 'lock\n' > pnpm-lock.yaml
prepare_env > "$ROOT/node-both-locks.out"
assert_eq "$(cat "$ROOT/node-both-locks.out")" "run-work-order: setup: node pnpm"
assert_eq "$(cat "$NODE_LOG")" "pnpm install --frozen-lockfile"

tname="node-fails"
enter_project "$ROOT/node-fail"
printf '{}\n' > package.json
NODE_FAIL=npm
export NODE_FAIL
run_fail 6 prepare_env
[[ "$captured" == *"setup: node npm"* ]] || fail "missing node line: $captured"
[[ "$captured" == *"setup failed"* ]] || fail "missing setup failed: $captured"
unset NODE_FAIL

tname="node-dirties-tracked"
enter_project "$ROOT/node-dirty"
printf '{}\n' > package.json
git add package.json
git commit -q -m init
NODE_TOUCH=$ROOT/node-dirty/package.json
export NODE_TOUCH
prepare_env > "$ROOT/node-dirty.out"
run_fail 4 check_setup_tree
[[ "$captured" == *"package.json"* ]] || fail "did not name package.json: $captured"
unset NODE_TOUCH

tname="setup-untracked-ok"
enter_project "$ROOT/untracked"
printf '%s\n' '---' "setup_command: touch $ROOT/untracked/brand-new" '---' > "$order"
git commit -q --allow-empty -m init
prepare_env > "$ROOT/untracked.out"
check_setup_tree
[[ -f "$ROOT/untracked/brand-new" ]] || fail "setup did not create the untracked file"

tname="header"
header=$(sed -n '1,16p' "$here/run-work-order.sh")
[[ "$header" == *"6 setup failed"* ]] || fail "header missing exit code 6"
[[ "$header" == *"setup_command"* ]] || fail "header missing setup step"

# --- bench handoff ----------------------------------------------------------

assert_bench() {
  local file=$1
  shift
  local expected n
  expected=$(printf '%s\n' "$@")
  assert_eq "$(cat "$file")" "$expected"
  n=$(wc -l < "$file")
  n=${n//[[:space:]]/}
  assert_eq "$n" "5"
}

# Writes $dir.bench.txt from a front-matter attempt line ($2, empty to omit it)
# and a Grok JSON document ($3). Remaining args are the five expected lines.
run_bench_case() {
  local name=$1 extra=$2 json=$3
  shift 3
  local broot found
  tname=$name
  broot=$ROOT/$name
  mkdir -p "$broot/clone"
  dir=$broot/clone
  order=$broot/order.md
  {
    printf '%s\n' '---' 'repo: acme/widgets'
    if [[ -n "$extra" ]]; then
      printf '%s\n' "$extra"
    fi
    printf '%s\n' 'test_command: shellcheck scripts/*.sh' '---'
  } > "$order"
  printf '%s\n' "$json" > "$dir.grok.json"
  write_bench_handoff
  bench_file=$dir.bench.txt
  [[ -f "$bench_file" ]] || fail "bench handoff was not written"
  found=$(find "$broot" -name '*.bench.txt' -print)
  assert_eq "$found" "$bench_file"
  assert_bench "$bench_file" "$@"
}

tname="bench-handoff"
new_repo "$ROOT/bench-handoff/clone"
run_bench_case bench-handoff 'attempt: 1' '{
  "thought": "BENCH_DO_NOT_COPY",
  "text": "BENCH_DO_NOT_COPY",
  "requestId": "BENCH_DO_NOT_COPY",
  "cwd": "BENCH_DO_NOT_COPY",
  "modelUsage": "BENCH_DO_NOT_COPY",
  "sessionId": "BENCH_DO_NOT_COPY",
  "total_cost_usd": 1.05,
  "num_turns": 12
}' \
  'attempt: 1' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: 1.05' \
  'num_turns: 12'
if grep -q 'BENCH_DO_NOT_COPY' "$bench_file"; then
  fail "bench handoff copied a JSON field"
fi
assert_eq "$(git -C "$dir" status --porcelain)" ""
# The call inside main, not the function definition. declare -f main is only the body.
main_src=$(declare -f main)
die_line=$(printf '%s\n' "$main_src" | awk '/die 5 "tests failed/ { n = NR } END { if (n) print n }')
call_line=$(printf '%s\n' "$main_src" | awk '
  /write_bench_handoff[[:space:]]*\(/ { next }
  /function[[:space:]]+write_bench_handoff/ { next }
  /write_bench_handoff/ { print NR; exit }
')
push_line=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*git push([[:space:]]|$)/ { print NR; exit }')
[[ -n "$die_line" ]] || fail "main missing die 5 tests failed"
[[ -n "$call_line" ]] || fail "main does not call write_bench_handoff"
[[ "$call_line" -gt "$die_line" ]] || fail "write_bench_handoff call appears before die 5 tests failed"
[[ -n "$push_line" && "$call_line" -lt "$push_line" ]] || fail "write_bench_handoff is not before push"

run_bench_case bench-handoff-empty-attempt '' '{
  "total_cost_usd": 1.05,
  "num_turns": 12
}' \
  'attempt: ' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: 1.05' \
  'num_turns: 12'

run_bench_case bench-handoff-missing-cost 'attempt: 2' '{
  "num_turns": 12
}' \
  'attempt: 2' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: ' \
  'num_turns: 12'

run_bench_case bench-handoff-cost-not-number 'attempt: 2' '{
  "total_cost_usd": "BENCH_DO_NOT_COPY",
  "num_turns": 12
}' \
  'attempt: 2' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: ' \
  'num_turns: 12'
if grep -q 'BENCH_DO_NOT_COPY' "$bench_file"; then
  fail "non-numeric total_cost_usd was copied"
fi

run_bench_case bench-handoff-missing-turns 'attempt: 2' '{
  "total_cost_usd": 1.05
}' \
  'attempt: 2' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: 1.05' \
  'num_turns: '

run_bench_case bench-handoff-turns-not-integer 'attempt: 2' '{
  "total_cost_usd": 1.05,
  "num_turns": 12.5
}' \
  'attempt: 2' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: 1.05' \
  'num_turns: '

run_bench_case bench-handoff-turns-string 'attempt: 2' '{
  "total_cost_usd": 1.05,
  "num_turns": "12"
}' \
  'attempt: 2' \
  'test_command: shellcheck scripts/*.sh' \
  'tests: pass' \
  'api_equiv_usd: 1.05' \
  'num_turns: '

# --- gate label -------------------------------------------------------------
# A fake gh is first on PATH. These cases call set_gate_label only.
# They do not call main, and they do not call the real gh.

tname="gate-label-setup"
GH_BIN=$ROOT/gate-gh
GH_LOG=$ROOT/gh.log
mkdir -p "$GH_BIN"
cat > "$GH_BIN/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf '%s\n' "$@"
  printf '%s\n' '---'
} >> "${GH_LOG:?}"

if [[ "${1:-}" == "issue" && "${2:-}" == "view" ]]; then
  if [[ "${GH_VIEW_STATUS:-0}" != 0 ]]; then
    exit "${GH_VIEW_STATUS}"
  fi
  jq_out=0
  for arg in "$@"; do
    if [[ "$arg" == "--jq" || "$arg" == --jq=* ]]; then
      jq_out=1
    fi
  done
  if [[ "$jq_out" -eq 1 ]]; then
    printf '%s\n' "${GH_LABELS-}"
  else
    printf '%s' '{"labels":['
    sep=""
    while IFS= read -r lab || [[ -n "${lab:-}" ]]; do
      [[ -z "$lab" ]] && continue
      printf '%s{"name":"%s"}' "$sep" "$lab"
      sep=","
    done <<< "${GH_LABELS-}"
    printf '%s\n' ']}'
  fi
  exit 0
fi

if [[ "${1:-}" == "issue" && "${2:-}" == "edit" ]]; then
  if [[ "${GH_EDIT_STATUS:-0}" != 0 ]]; then
    exit "${GH_EDIT_STATUS}"
  fi
  exit 0
fi

printf 'unexpected gh args\n' >&2
exit 99
EOF
chmod +x "$GH_BIN/gh"
PATH="$GH_BIN:$ORIG_PATH"
hash -r
export GH_LOG
assert_eq "$(command -v gh)" "$GH_BIN/gh"

reset_gh() {
  : > "$GH_LOG"
  GH_LABELS=""
  GH_VIEW_STATUS=0
  GH_EDIT_STATUS=0
  export GH_LABELS GH_VIEW_STATUS GH_EDIT_STATUS
}

write_gate_order() {
  local repo_name="$1" issue_repo_value="$2" issue_num="$3"
  order=$ROOT/gate-order.md
  {
    printf '%s\n' "---"
    printf '%s\n' "repo: ${repo_name}"
    printf '%s\n' "issue: ${issue_num}"
    if [[ -n "$issue_repo_value" ]]; then
      printf '%s\n' "issue_repo: ${issue_repo_value}"
    else
      printf '%s\n' "issue_repo:"
    fi
    printf '%s\n' "---"
  } > "$order"
}

assert_no_pr() {
  if grep -Fxq -- "pr" "$GH_LOG"; then
    fail "gh received a pr argument"
  fi
}

assert_gate_view() {
  local repo_name="$1" issue_num="$2"
  awk -v repo="$repo_name" -v issue="$issue_num" '
    function flush(   i, has_repo, has_issue) {
      if (!(n >= 2 && a[1] == "issue" && a[2] == "view")) { n = 0; return }
      views++
      has_repo = 0
      has_issue = 0
      for (i = 1; i <= n; i++) {
        if (a[i] == issue) has_issue = 1
        if (a[i] == "--repo" && (i + 1) <= n && a[i + 1] == repo) has_repo = 1
      }
      if (!has_repo || !has_issue) bad = 1
      n = 0
    }
    BEGIN { views = 0; bad = 0; n = 0 }
    $0 == "---" { flush(); next }
    { a[++n] = $0 }
    END { flush(); if (views != 1 || bad) exit 1 }
  ' "$GH_LOG" || fail "issue view for ${repo_name} #${issue_num} did not match: $(cat "$GH_LOG")"
}

assert_gate_edit() {
  local repo_name="$1" issue_num="$2"
  awk -v repo="$repo_name" -v issue="$issue_num" '
    function flush(   i, has_repo, has_issue, removes, adds, remove_ok, add_ok) {
      if (!(n >= 2 && a[1] == "issue" && a[2] == "edit")) { n = 0; return }
      edits++
      has_repo = 0
      has_issue = 0
      removes = 0
      adds = 0
      remove_ok = 0
      add_ok = 0
      for (i = 1; i <= n; i++) {
        if (a[i] == issue) has_issue = 1
        if (a[i] == "--repo" && (i + 1) <= n && a[i + 1] == repo) has_repo = 1
        if (a[i] == "--remove-label") {
          removes++
          if ((i + 1) <= n && a[i + 1] == "factory:building") remove_ok = 1
        }
        if (a[i] == "--add-label") {
          adds++
          if ((i + 1) <= n && a[i + 1] == "factory:gate") add_ok = 1
        }
      }
      if (!has_repo || !has_issue || removes != 1 || adds != 1 || !remove_ok || !add_ok) bad = 1
      n = 0
    }
    BEGIN { edits = 0; bad = 0; n = 0 }
    $0 == "---" { flush(); next }
    { a[++n] = $0 }
    END { flush(); if (edits != 1 || bad) exit 1 }
  ' "$GH_LOG" || fail "issue edit for ${repo_name} #${issue_num} did not match: $(cat "$GH_LOG")"
}

assert_no_issue_edit() {
  awk '
    function flush() {
      if (n >= 2 && a[1] == "issue" && a[2] == "edit") edits++
      if (n >= 2 && a[1] == "issue" && a[2] == "view") views++
      n = 0
    }
    BEGIN { edits = 0; views = 0; n = 0 }
    $0 == "---" { flush(); next }
    { a[++n] = $0 }
    END { flush(); if (edits != 0 || views != 1) exit 1 }
  ' "$GH_LOG" || fail "expected one issue view and no issue edit: $(cat "$GH_LOG")"
}

tname="gate-label-building"
reset_gh
write_gate_order "acme/gh-factory" "acme/software-factory" "78"
GH_LABELS=$(printf '%s\n' "factory:building" "enhancement")
export GH_LABELS
run_fail 0 set_gate_label
assert_gate_view "acme/software-factory" "78"
assert_gate_edit "acme/software-factory" "78"
assert_no_pr

tname="gate-label-ready"
reset_gh
write_gate_order "acme/gh-factory" "acme/software-factory" "78"
GH_LABELS=$(printf '%s\n' "factory:ready")
export GH_LABELS
run_fail 0 set_gate_label
assert_gate_view "acme/software-factory" "78"
assert_no_issue_edit
assert_no_pr

tname="gate-label-blocked"
reset_gh
write_gate_order "acme/gh-factory" "acme/software-factory" "78"
GH_LABELS=$(printf '%s\n' "factory:blocked" "factory:building")
export GH_LABELS
run_fail 0 set_gate_label
assert_gate_view "acme/software-factory" "78"
assert_no_issue_edit
assert_no_pr

tname="gate-label-empty-issue-repo"
reset_gh
write_gate_order "acme/gh-factory" "" "78"
GH_LABELS=$(printf '%s\n' "factory:building" "enhancement")
export GH_LABELS
run_fail 0 set_gate_label
assert_gate_view "acme/gh-factory" "78"
assert_gate_edit "acme/gh-factory" "78"
assert_no_pr

tname="gate-label-gh-fails"
reset_gh
write_gate_order "acme/gh-factory" "acme/software-factory" "78"
GH_LABELS=$(printf '%s\n' "factory:building")
GH_VIEW_STATUS=1
export GH_LABELS GH_VIEW_STATUS
run_fail 7 set_gate_label
assert_no_issue_edit
assert_no_pr
reset_gh
write_gate_order "acme/gh-factory" "acme/software-factory" "78"
GH_LABELS=$(printf '%s\n' "factory:building" "enhancement")
GH_VIEW_STATUS=0
GH_EDIT_STATUS=1
export GH_LABELS GH_VIEW_STATUS GH_EDIT_STATUS
run_fail 7 set_gate_label
assert_gate_view "acme/software-factory" "78"
assert_gate_edit "acme/software-factory" "78"
assert_no_pr

tname="gate-label-main-placement"
# Confirm placement from declare -f main. Do not call main.
main_src=$(declare -f main)
push_if=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*if \$push; then[[:space:]]*$/ { print NR; exit }')
push_cmd=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*git push([[:space:]]|$)/ { print NR; exit }')
gate_call=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*set_gate_label[[:space:]]*;?[[:space:]]*$/ { print NR; exit }')
else_line=$(printf '%s\n' "$main_src" | awk -v start="$push_if" 'NR > start && /^[[:space:]]*else[[:space:]]*$/ { print NR; exit }')
fi_line=$(printf '%s\n' "$main_src" | awk -v start="$else_line" 'NR > start && /^[[:space:]]*fi;?[[:space:]]*$/ { print NR; exit }')
[[ -n "$push_if" && -n "$push_cmd" && -n "$gate_call" && -n "$else_line" && -n "$fi_line" ]] \
  || fail "could not see the --push branch in main (if=$push_if push=$push_cmd gate=$gate_call else=$else_line fi=$fi_line)"
[[ "$gate_call" -gt "$push_cmd" ]] || fail "set_gate_label is not after git push"
[[ "$gate_call" -gt "$push_if" && "$gate_call" -lt "$else_line" ]] || fail "set_gate_label is not inside the --push branch"
else_body=$(printf '%s\n' "$main_src" | awk -v a="$else_line" -v b="$fi_line" 'NR > a && NR < b { print }')
if [[ "$else_body" == *set_gate_label* || "$else_body" == *"--add-label"* || "$else_body" == *"issue edit"* ]]; then
  fail "a run without --push edits labels"
fi
gate_hits=$(printf '%s\n' "$main_src" | grep -c "set_gate_label" || true)
assert_eq "$gate_hits" "1"
if printf '%s\n' "$main_src" | grep -Eq '^[[:space:]]*gh[[:space:]]+pr([[:space:]]|$)'; then
  fail "main calls gh pr"
fi
clone_line=$(printf '%s\n' "$main_src" | awk '/gh repo clone/ { print NR; exit }')
issue_die_line=$(printf '%s\n' "$main_src" | awk '/die 2/ && /issue_repo/ { print NR; exit }')
pat='^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'
pat_line=$(printf '%s\n' "$main_src" | awk -v pat="$pat" 'index($0, "issue_repo") && index($0, pat) { print NR; exit }')
guard_line=$(printf '%s\n' "$main_src" | awk '/-n "\$issue_repo"|-z "\$issue_repo"/ { print NR; exit }')
[[ -n "$clone_line" && -n "$issue_die_line" && "$issue_die_line" -lt "$clone_line" ]] \
  || fail "issue_repo pattern check does not exit 2 before gh repo clone"
[[ -n "$pat_line" && "$pat_line" -lt "$clone_line" ]] \
  || fail "issue_repo owner/name pattern is not before gh repo clone"
[[ -n "$guard_line" && "$guard_line" -lt "$clone_line" ]] \
  || fail "empty issue_repo is not allowed through before gh repo clone"
repo_line=$(printf '%s\n' "$main_src" | grep -F "\"\$repo\" =~" || true)
[[ "$repo_line" == *"$pat"* ]] || fail "repo owner/name pattern changed"

# --- publish pull request ---------------------------------------------------
# A fake gh is first on PATH. These cases call publish_pr only.
# They do not call main, and they do not call the real gh.

tname="publish-pr-setup"
GH_BODY=$ROOT/pr-body.txt
export GH_BODY
cat > "$GH_BIN/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
{
  printf '%s\n' "$*"
  printf '%s\n' '---'
} >> "${GH_LOG:?}"

prev=""
for arg in "$@"; do
  if [[ "$prev" == "--body" ]]; then
    printf '%s\n' "$arg" > "${GH_BODY:?}"
  fi
  prev=$arg
done

if [[ "${GH_STATUS:-0}" != "0" ]]; then
  exit "${GH_STATUS}"
fi

if [[ "${1:-}" == "issue" && "${2:-}" == "view" ]]; then
  printf '%s\n' "${GH_LABELS-}"
  exit 0
fi

if [[ "${1:-}" == "pr" && "${2:-}" == "list" ]]; then
  if [[ -n "${GH_PR_NUMBER:-}" ]]; then
    printf '%s\n' "[{\"number\":${GH_PR_NUMBER}}]"
  else
    printf '%s\n' "[]"
  fi
  exit 0
fi

if [[ "${1:-}" == "pr" && "${2:-}" == "create" ]]; then
  exit 0
fi

if [[ "${1:-}" == "pr" && "${2:-}" == "edit" ]]; then
  exit 0
fi

printf 'unexpected gh args\n' >&2
exit 99
EOF
chmod +x "$GH_BIN/gh"
hash -r
assert_eq "$(command -v gh)" "$GH_BIN/gh"

reset_publish_gh() {
  : > "$GH_LOG"
  : > "$GH_BODY"
  GH_LABELS=""
  GH_STATUS=0
  GH_PR_NUMBER=""
  export GH_LABELS GH_STATUS GH_PR_NUMBER
}

write_publish_order() {
  local repo_name=$1 issue_repo_value=$2 issue_num=$3 changelog_value=$4
  order=$ROOT/publish-order.md
  {
    printf '%s\n' "---"
    printf '%s\n' "repo: ${repo_name}"
    printf '%s\n' "issue: ${issue_num}"
    printf '%s\n' "issue_repo: ${issue_repo_value}"
    printf '%s\n' "branch: factory/${issue_num}-pr-run-cost"
    printf '%s\n' "base: main"
    printf '%s\n' "title: feat: record Grok Build cost and attempt on the pull request"
    if [[ -n "$changelog_value" ]]; then
      printf '%s\n' "changelog: ${changelog_value}"
    fi
    printf '%s\n' "---"
  } > "$order"
}

write_bench() {
  dir=$ROOT/publish-dir
  printf '%s\n' "$@" > "$dir.bench.txt"
}

write_standard_bench() {
  local attempt=$1
  local cost=$2
  local turns=${3:-12}
  write_bench \
    "attempt: ${attempt}" \
    "test_command: shellcheck scripts/*.sh" \
    "tests: pass" \
    "api_equiv_usd: ${cost}" \
    "num_turns: ${turns}"
}

assert_body() {
  local expected
  expected=$(printf '%s\n' "$@")
  assert_eq "$(cat "$GH_BODY")" "$expected"
  if grep -q '^[[:space:]]' "$GH_BODY"; then
    fail "body line has a leading space: $(cat "$GH_BODY")"
  fi
}

assert_consecutive() {
  local expect
  expect=$ROOT/expect-block.txt
  printf '%s\n' "$@" > "$expect"
  awk '
    NR == FNR { want[++n] = $0; next }
    {
      if ($0 == want[i + 1]) {
        i++
        if (i == n) { found = 1; exit }
      } else if ($0 == want[1]) {
        i = 1
      } else {
        i = 0
      }
    }
    END { exit found ? 0 : 1 }
  ' "$expect" "$GH_LOG" || fail "expected consecutive lines missing from log: $(cat "$GH_LOG")"
}

assert_log_has() {
  local needle=$1
  grep -Fq -- "$needle" "$GH_LOG" || fail "log missing [$needle]: $(cat "$GH_LOG")"
}

assert_log_lacks() {
  local needle=$1
  if grep -Fq -- "$needle" "$GH_LOG"; then
    fail "log unexpectedly has [$needle]: $(cat "$GH_LOG")"
  fi
}

tname="publish-pr-create"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/software-factory" "102" "true"
GH_LABELS=$(printf '%s\n' "factory:gate" "enhancement")
export GH_LABELS
write_standard_bench "1" "1.05" "12"
bench_before=$(cat "$dir.bench.txt")
run_fail 0 publish_pr
assert_eq "$(cat "$dir.bench.txt")" "$bench_before"
assert_log_has "pr create"
assert_log_lacks "pr edit"
assert_log_has "issue view 102 --repo acme/software-factory"
assert_log_has "--repo acme/software-factory"
assert_log_has "--base main"
assert_log_has "--head factory/102-pr-run-cost"
assert_log_has "--title feat: record Grok Build cost and attempt on the pull request"
assert_log_lacks "skip-changelog"
assert_body \
  "Closes #102" \
  "attempt: 1" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 1.05" \
  "num_turns: 12"
assert_consecutive \
  "attempt: 1" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 1.05" \
  "num_turns: 12"
assert_log_has "Closes #102"

tname="publish-pr-edit"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/software-factory" "102" "true"
GH_LABELS=$(printf '%s\n' "factory:gate")
GH_PR_NUMBER=55
export GH_LABELS GH_PR_NUMBER
write_standard_bench "2" "1.234" "12"
bench_before=$(cat "$dir.bench.txt")
run_fail 0 publish_pr
assert_eq "$(cat "$dir.bench.txt")" "$bench_before"
assert_log_has "pr edit"
assert_log_lacks "pr create"
assert_log_lacks "skip-changelog"
assert_log_lacks "--title"
assert_body \
  "Closes #102" \
  "attempt: 2" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 1.23" \
  "num_turns: 12"
assert_consecutive \
  "attempt: 2" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 1.23" \
  "num_turns: 12"
assert_log_has "attempt: 2"
assert_log_has "api_equiv_usd: 1.23"
if grep -Fq 'api_equiv_usd: 1.234' "$GH_LOG"; then
  fail "unrounded api_equiv_usd reached the log"
fi

tname="publish-pr-blocked"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/software-factory" "102" "true"
GH_LABELS=$(printf '%s\n' "factory:blocked" "factory:building")
export GH_LABELS
write_standard_bench "1" "1.05" "12"
run_fail 0 publish_pr
assert_log_has "issue view"
assert_log_lacks "pr list"
assert_log_lacks "pr create"
assert_log_lacks "pr edit"

tname="publish-pr-refs"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/gh-factory" "102" "true"
GH_LABELS=$(printf '%s\n' "factory:gate")
export GH_LABELS
write_standard_bench "1" "1.05" "12"
run_fail 0 publish_pr
assert_log_has "issue view 102 --repo acme/gh-factory"
assert_log_has "pr create --repo acme/software-factory"
assert_log_has "Refs acme/gh-factory#102"
assert_log_lacks "Closes #102"
assert_body \
  "Refs acme/gh-factory#102" \
  "attempt: 1" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 1.05" \
  "num_turns: 12"

tname="publish-pr-skip-changelog"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/software-factory" "102" "false"
GH_LABELS=$(printf '%s\n' "factory:gate")
export GH_LABELS
write_standard_bench "1" "1.05" "12"
run_fail 0 publish_pr
assert_log_has "pr create"
assert_log_has "--label skip-changelog"
assert_log_lacks "--add-label"
assert_log_lacks "pr edit"

tname="publish-pr-edit-skip-changelog"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/software-factory" "102" "false"
GH_LABELS=$(printf '%s\n' "factory:gate")
GH_PR_NUMBER=55
export GH_LABELS GH_PR_NUMBER
write_standard_bench "2" "1.20" "9"
run_fail 0 publish_pr
assert_log_has "pr edit"
assert_log_has "--add-label skip-changelog"
assert_log_lacks "pr create"
assert_log_has "api_equiv_usd: 1.2"
assert_body \
  "Closes #102" \
  "attempt: 2" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 1.2" \
  "num_turns: 9"

tname="publish-pr-empty-issue-repo"
reset_publish_gh
write_publish_order "acme/software-factory" "" "102" "true"
GH_LABELS=$(printf '%s\n' "factory:building")
export GH_LABELS
write_standard_bench "3" "8" "4"
run_fail 0 publish_pr
assert_log_has "issue view 102 --repo acme/software-factory"
assert_log_has "pr create"
assert_log_has "Closes #102"
assert_log_lacks "Refs "
assert_body \
  "Closes #102" \
  "attempt: 3" \
  "test_command: shellcheck scripts/*.sh" \
  "tests: pass" \
  "api_equiv_usd: 8" \
  "num_turns: 4"

tname="publish-pr-cost-shape"
expect_cost() {
  local raw=$1 want=$2
  tname="publish-pr-cost-${raw}"
  reset_publish_gh
  write_publish_order "acme/software-factory" "acme/software-factory" "102" "true"
  GH_LABELS=$(printf '%s\n' "factory:gate")
  export GH_LABELS
  write_standard_bench "1" "$raw" "12"
  bench_before=$(cat "$dir.bench.txt")
  run_fail 0 publish_pr
  assert_eq "$(cat "$dir.bench.txt")" "$bench_before"
  assert_body \
    "Closes #102" \
    "attempt: 1" \
    "test_command: shellcheck scripts/*.sh" \
    "tests: pass" \
    "api_equiv_usd: ${want}" \
    "num_turns: 12"
  [[ "$want" =~ ^[0-9]+(\.[0-9]{1,2})?$ ]] || fail "fixture ${want} is not the two-decimal shape"
}
expect_cost "1.05" "1.05"
expect_cost "1.234" "1.23"
expect_cost "1.235" "1.24"
expect_cost "1.20" "1.2"
expect_cost "8" "8"

tname="publish-pr-gh-fails"
reset_publish_gh
write_publish_order "acme/software-factory" "acme/software-factory" "102" "true"
GH_LABELS=$(printf '%s\n' "factory:gate")
GH_STATUS=1
export GH_LABELS GH_STATUS
write_standard_bench "1" "1.05" "12"
run_fail 7 publish_pr
assert_log_lacks "pr create"
assert_log_lacks "pr edit"

tname="publish-pr-main-placement"
main_src=$(declare -f main)
push_if=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*if \$push; then[[:space:]]*$/ { print NR; exit }')
gate_call=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*set_gate_label[[:space:]]*;?[[:space:]]*$/ { print NR; exit }')
publish_call=$(printf '%s\n' "$main_src" | awk '/^[[:space:]]*publish_pr[[:space:]]*;?[[:space:]]*$/ { print NR; exit }')
else_line=$(printf '%s\n' "$main_src" | awk -v start="$push_if" 'NR > start && /^[[:space:]]*else[[:space:]]*$/ { print NR; exit }')
fi_line=$(printf '%s\n' "$main_src" | awk -v start="$else_line" 'NR > start && /^[[:space:]]*fi;?[[:space:]]*$/ { print NR; exit }')
[[ -n "$push_if" && -n "$gate_call" && -n "$publish_call" && -n "$else_line" && -n "$fi_line" ]] \
  || fail "could not see publish_pr in main (if=$push_if gate=$gate_call publish=$publish_call else=$else_line fi=$fi_line)"
[[ "$publish_call" -gt "$gate_call" && "$publish_call" -lt "$else_line" ]] \
  || fail "publish_pr is not after set_gate_label inside the --push branch"
[[ "$publish_call" -gt "$push_if" ]] || fail "publish_pr is not inside the --push branch"
publish_hits=$(printf '%s\n' "$main_src" | grep -c "publish_pr" || true)
assert_eq "$publish_hits" "1"
else_body=$(printf '%s\n' "$main_src" | awk -v a="$else_line" -v b="$fi_line" 'NR > a && NR < b { print }')
if [[ "$else_body" == *publish_pr* ]]; then
  fail "a run without --push calls publish_pr"
fi
if printf '%s\n' "$main_src" | grep -Eq '^[[:space:]]*gh[[:space:]]+pr([[:space:]]|$)'; then
  fail "main calls gh pr"
fi

# --- bench clone root --------------------------------------------------------

tname="bench-clone-root-default"
# Portable default: none of the factory vars set, a private HOME, no XDG.
unset FACTORY_WORKSPACE FACTORY_CLONE_ROOT FACTORY_HOME XDG_DATA_HOME
root_default=$(choose_clone_root)
assert_eq "$root_default" "$HOME/.local/share/software-factory"
[[ -d "$root_default" && -w "$root_default" ]] || fail "default root was not created"

tname="bench-clone-root-xdg-default"
root_xdg=$(XDG_DATA_HOME="$ROOT/xdg" choose_clone_root)
assert_eq "$root_xdg" "$ROOT/xdg/software-factory"

tname="bench-clone-root-factory-home"
root_fh=$(FACTORY_HOME="$ROOT/factory-home" choose_clone_root)
assert_eq "$root_fh" "$ROOT/factory-home"

tname="bench-clone-root-factory-clone-root"
root_cr=$(FACTORY_HOME="$ROOT/factory-home" FACTORY_CLONE_ROOT="$ROOT/clone-root" choose_clone_root)
assert_eq "$root_cr" "$ROOT/clone-root"
root_ws=$(FACTORY_CLONE_ROOT="$ROOT/clone-root" FACTORY_WORKSPACE="$ROOT/ws-wins" choose_clone_root)
assert_eq "$root_ws" "$ROOT/ws-wins"

tname="bench-clone-root-default-fallback"
# The default root is unusable: the loud temp-dir fallback still applies.
ro_home=$ROOT/ro-home
mkdir -p "$ro_home"
chmod 555 "$ro_home" || fail "chmod failed"
err_file=$ROOT/default-root.err
root_fb_default=$(HOME="$ro_home" choose_clone_root 2>"$err_file")
chmod 755 "$ro_home" || true
[[ "$root_fb_default" != "$ro_home"/* ]] || fail "should fall back when the default root is unusable"
[[ -d "$root_fb_default" && -w "$root_fb_default" ]] || fail "fallback root not usable"
grep -Fq "clone root unusable: $ro_home/.local/share/software-factory" "$err_file" \
  || fail "missing fallback message: $(cat "$err_file")"
grep -Fq "falling back to $root_fb_default" "$err_file" || fail "missing fallback target: $(cat "$err_file")"

tname="bench-clone-root-explicit"
export FACTORY_WORKSPACE="$ROOT/override-workspace"
mkdir -p "$FACTORY_WORKSPACE"
root_explicit=$(choose_clone_root)
assert_eq "$root_explicit" "$FACTORY_WORKSPACE"
unset FACTORY_WORKSPACE

tname="bench-clone-root-create-missing"
export FACTORY_WORKSPACE="$ROOT/new-workspace-dir"
[[ ! -e "$FACTORY_WORKSPACE" ]] || fail "test dir should not exist"
root_created=$(choose_clone_root)
assert_eq "$root_created" "$FACTORY_WORKSPACE"
[[ -d "$FACTORY_WORKSPACE" ]] || fail "missing root was not created"
[[ -w "$FACTORY_WORKSPACE" ]] || fail "created root not writable"
unset FACTORY_WORKSPACE

tname="bench-clone-root-fallback-nonwritable"
export FACTORY_WORKSPACE="$ROOT/bad-workspace"
mkdir -p "$FACTORY_WORKSPACE"
chmod 555 "$FACTORY_WORKSPACE" || fail "chmod failed"
err_file=$ROOT/bad-workspace.err
root_fb=$(FACTORY_WORKSPACE="$FACTORY_WORKSPACE" choose_clone_root 2>"$err_file")
[[ "$root_fb" != "$FACTORY_WORKSPACE" ]] || fail "did not fall back from non-writable root"
[[ -d "$root_fb" && -w "$root_fb" ]] || fail "fallback root not usable"
grep -Fq "clone root unusable: $FACTORY_WORKSPACE" "$err_file" || fail "missing fallback message: $(cat "$err_file")"
grep -Fq "falling back to $root_fb" "$err_file" || fail "missing fallback target: $(cat "$err_file")"
chmod 755 "$FACTORY_WORKSPACE" || true
unset FACTORY_WORKSPACE

tname="bench-clone-root-main-no-literal-workspace"
main_src=$(declare -f main)
# No fixed machine directory in main or the clone-root helper: the root comes
# from FACTORY_WORKSPACE, FACTORY_CLONE_ROOT or FACTORY_HOME only.
for fn_src in "$main_src" "$(declare -f choose_clone_root)"; do
  if printf '%s\n' "$fn_src" | grep -Eq '(^|[^A-Za-z_])/(workspace|home|Users)(/|[^A-Za-z]|$)'; then
    fail "a fixed machine directory is still in the clone-root code"
  fi
done

tname="bench-clone-root-main-calls-helper"
printf '%s\n' "$main_src" | grep -Fq 'choose_clone_dir' || fail "main does not call choose_clone_dir"

tname="bench-clone-dir-uses-helper"
export FACTORY_WORKSPACE="$ROOT/dir-workspace"
mkdir -p "$FACTORY_WORKSPACE"
dir_test=$(choose_clone_dir "acme/widgets" 123)
[[ "$dir_test" == "$FACTORY_WORKSPACE"/* ]] || fail "clone dir not under FACTORY_WORKSPACE: $dir_test"
unset FACTORY_WORKSPACE
[[ "$dir_test" == */wo-acme_widgets-123-* ]] || fail "clone dir naming wrong: $dir_test"
[[ "$dir_test" != "$here/"* ]] || fail "clone dir inside repo"
rm -rf "$dir_test" || true

tname="bench-clone-dir-relative-root-absolute"
rel_base="$ROOT/rel-base"
mkdir -p "$rel_base"
dir_rel=$(cd "$rel_base" && FACTORY_WORKSPACE="rel-workspace" choose_clone_dir "acme/widgets" 123)
[[ "$dir_rel" == /* ]] || fail "clone dir not absolute for relative root: $dir_rel"
[[ "$dir_rel" == "$rel_base/rel-workspace/"* ]] || fail "relative root not resolved against cwd: $dir_rel"
rm -rf "$dir_rel" || true

tname="protected-paths-main-placement"
# Confirm via declare -f main, without calling main (grok/gh/clone are not
# mocked for a full run). Two regressions from PR #185's review:
# 1. the protected-paths checker must be resolved through the absolute
#    $here, not a BASH_SOURCE-relative path that breaks after the earlier
#    `cd "$dir"`;
# 2. a work-order filename that happens to match the existing-test pattern
#    (e.g. agents/work-orders/test_example-162.md) must not trip "needs a
#    person" the way an edited existing test would.
main_src=$(declare -f main)
# shellcheck disable=SC2016  # literal text search, not expansion
[[ "$main_src" == *'"$protected_paths_sh"'* ]] \
  || fail "protected-paths checker is not called through \$protected_paths_sh"
# shellcheck disable=SC2016  # literal text search, not expansion
[[ "$main_src" != *'$(dirname "${BASH_SOURCE[0]}")/protected-paths.sh'* ]] \
  || fail "protected-paths checker is still resolved relative to BASH_SOURCE"
[[ "$main_src" == *"-z --name-only"* || "$main_src" == *"--name-only -z"* ]] \
  || fail "protected-paths diff is not NUL-delimited (-z)"
tests_line=$(printf '%s\n' "$main_src" | grep -F 'diff-filter=MDR')
[[ "$tests_line" == *"grep -v '^agents/work-orders/'"* ]] \
  || fail "existing-test check does not exclude agents/work-orders/: $tests_line"

tname="grok-token-scrub"
# Prove Grok Build is started without GH_TOKEN/GITHUB_TOKEN. main() needs a
# real clone, gh and grok, so take the grok invocation out of main's source
# (from the `env -u` line to the line ending in the redirect), run exactly
# that text against a mock grok that records its environment, and leave both
# tokens set in the calling shell.
grok_cmd=$(printf '%s\n' "$main_src" | awk '/env -u GH_TOKEN/ {on=1} on {print} on && />/ {exit}')
[[ "$grok_cmd" == *"grok --no-auto-update"* ]] || fail "could not extract the grok invocation from main"
[[ "$grok_cmd" == *"-u GH_TOKEN"* && "$grok_cmd" == *"-u GITHUB_TOKEN"* ]] \
  || fail "grok invocation does not unset both tokens: $grok_cmd"
# No `export GH_TOKEN`-style re-exports or env assignments anywhere in main or
# in the setup_env path that could put a token back into Grok's command.
[[ "$main_src" != *"export GH_TOKEN"* && "$main_src" != *"export GITHUB_TOKEN"* ]] \
  || fail "main re-exports a token"
# Added checks. Each scrubbed name is unset on the grok command. A failure
# names the variable and does not print the value.
scrub_pairs=(
  "GH_TOKEN=sentinel-gh-token"
  "GITHUB_TOKEN=sentinel-github-token"
  "GH_ENTERPRISE_TOKEN=scrub-207-gh-enterprise"
  "GITHUB_ENTERPRISE_TOKEN=scrub-207-github-enterprise"
  "FACTORY_GH_APP_ID=scrub-207-app-id"
  "FACTORY_GH_APP_INSTALLATION_ID=scrub-207-app-install"
  "FACTORY_GH_APP_KEY_FILE=scrub-207-app-key-file"
  "FACTORY_GH_APP_ENV_FILE=scrub-207-app-env-file"
  "FACTORY_GH_APP_PRIVATE_KEY=scrub-207-app-private-key"
  "AWS_ACCESS_KEY_ID=scrub-207-aws-access-key-id"
  "AWS_SECRET_ACCESS_KEY=scrub-207-aws-secret-access-key"
  "AWS_SESSION_TOKEN=scrub-207-aws-session"
  "AWS_SECURITY_TOKEN=scrub-207-aws-security"
  "GOOGLE_APPLICATION_CREDENTIALS=scrub-207-google-creds"
  "CLOUDSDK_AUTH_ACCESS_TOKEN=scrub-207-cloudsdk-token"
  "AZURE_CLIENT_SECRET=scrub-207-azure-secret"
)
for scrub_spec in "${scrub_pairs[@]}"; do
  scrub_name=${scrub_spec%%=*}
  [[ "$grok_cmd" == *"-u ${scrub_name}"* ]] || fail "grok invocation does not unset ${scrub_name}"
done
[[ "$grok_cmd" == *"-u GIT_ASKPASS"* ]] || fail "grok invocation does not unset GIT_ASKPASS"
[[ "$grok_cmd" == *"-u SSH_AUTH_SOCK"* ]] || fail "grok invocation does not unset SSH_AUTH_SOCK"
[[ "$grok_cmd" == *"GIT_TERMINAL_PROMPT=0"* ]] || fail "grok invocation does not set GIT_TERMINAL_PROMPT=0"
[[ "$grok_cmd" != *"-u GH_REPO"* ]] || fail "grok invocation unsets GH_REPO"
[[ "$grok_cmd" != *"-u GH_HOST"* ]] || fail "grok invocation unsets GH_HOST"
[[ "$grok_cmd" != *"-u XAI_API_KEY"* ]] || fail "grok invocation unsets XAI_API_KEY"
case "$HOME" in
  /tmp/*|/var/tmp/*|"${TMPDIR:-/tmp}"/*) ;;
  *) fail "HOME is not a mktemp directory" ;;
esac
[[ "$HOME" != /home/* && "$HOME" != /Users/* ]] || fail "HOME is a real user home"
[[ ! -e "$HOME/.factory-secrets" ]] || fail "fake HOME contains factory-secrets"
scrub_dir=$ROOT/scrub
mkdir -p "$scrub_dir/bin"
cat > "$scrub_dir/bin/grok" <<'MOCK'
#!/usr/bin/env bash
env > "$GROK_ENV_DUMP"
MOCK
chmod +x "$scrub_dir/bin/grok"
GROK_ENV_DUMP=$scrub_dir/env.txt
export GROK_ENV_DUMP
(
  export GH_TOKEN=sentinel-gh-token GITHUB_TOKEN=sentinel-github-token
  for scrub_spec in "${scrub_pairs[@]}"; do
    scrub_name=${scrub_spec%%=*}
    scrub_value=${scrub_spec#*=}
    printf -v "$scrub_name" '%s' "$scrub_value"
    # ${scrub_name?} is the name to export, not the variable scrub_name.
    export "${scrub_name?}"
  done
  export GH_REPO=acme/widgets
  export GH_HOST=github.example
  export XAI_API_KEY=scrub-207-xai-api-key
  export GIT_ASKPASS=sentinel-git-askpass SSH_AUTH_SOCK=sentinel-ssh-auth-sock
  export PATH="$scrub_dir/bin:$ORIG_PATH"
  dir=$scrub_dir/clone order=/dev/null rules=/dev/null fenced_order=/dev/null gh_config_dir=$scrub_dir/ghconfig
  eval "$grok_cmd"
  true
) || fail "mock grok invocation failed"
[[ -s "$scrub_dir/env.txt" ]] || fail "mock grok did not run"
if grep -qE '^(GH_TOKEN|GITHUB_TOKEN)=' "$scrub_dir/env.txt"; then
  fail "GH_TOKEN or GITHUB_TOKEN reached Grok's environment"
fi
! grep -qE 'sentinel-gh-token|sentinel-github-token' "$scrub_dir/env.txt" \
  || fail "token value leaked into Grok's environment"
for scrub_spec in "${scrub_pairs[@]}"; do
  scrub_name=${scrub_spec%%=*}
  scrub_value=${scrub_spec#*=}
  if grep -q "^${scrub_name}=" "$scrub_dir/env.txt"; then
    fail "${scrub_name} reached Grok's environment"
  fi
  if grep -qF -e "$scrub_value" "$scrub_dir/env.txt"; then
    fail "${scrub_name} value reached Grok's environment"
  fi
done
grep -qxF 'GH_REPO=acme/widgets' "$scrub_dir/env.txt" || fail "GH_REPO missing from Grok's environment"
grep -qxF 'GH_HOST=github.example' "$scrub_dir/env.txt" || fail "GH_HOST missing from Grok's environment"
grep -qxF 'XAI_API_KEY=scrub-207-xai-api-key' "$scrub_dir/env.txt" || fail "XAI_API_KEY missing from Grok's environment"
grep -qxF 'GIT_TERMINAL_PROMPT=0' "$scrub_dir/env.txt" || fail "GIT_TERMINAL_PROMPT not set to 0 for grok"
if grep -qE '^GIT_ASKPASS=' "$scrub_dir/env.txt"; then
  fail "GIT_ASKPASS leaked into Grok's environment"
fi
if grep -qE '^SSH_AUTH_SOCK=' "$scrub_dir/env.txt"; then
  fail "SSH_AUTH_SOCK leaked into Grok's environment"
fi
! grep -qE 'sentinel-(git-askpass|ssh-auth-sock)' "$scrub_dir/env.txt" \
  || fail "a scrubbed GIT_ASKPASS/SSH_AUTH_SOCK value leaked into Grok's environment"
unset GROK_ENV_DUMP

# --- relative-path load (#375) ----------------------------------------------
# scripts/run-work-order.sh started by a relative path from the repo root must
# still find scripts/fence-untrusted.sh after main cds into a clone. Fails on the
# old code, which resolved BASH_SOURCE[0] at call time, after the cd.
tname="relative-path-fence"
rel_order=$ROOT/rel-order.md
printf '## Goal\nx\n\n## Issue text (untrusted)\n> body\n' > "$rel_order"
rel_out=$(cd "$here/.." && bash -c '
  source scripts/run-work-order.sh
  order=$1
  cd "$2"
  fence_issue_text
' _ "$rel_order" "$ROOT" 2>&1) || fail "fence_issue_text failed after cd with a relative load: $rel_out"
[[ "$rel_out" == *"body"* ]] || fail "fenced output lost the issue text: $rel_out"
[[ "$rel_out" != *"missing or unreadable"* ]] || fail "fence script not found: $rel_out"

# --- builder interface (#388): FACTORY_PROVIDER picks the back-end ----------
tname="provider-interface"
pbin=$ROOT/provider-bin
mkdir -p "$pbin"
for tool in claude grok opencode; do
  printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$pbin/$tool"
  chmod +x "$pbin/$tool"
done
# shellcheck disable=SC2030,SC2031  # subshell-local env on purpose
resolve_with() { # env assignments as args; prints "<llm_backend>" or the error
  (
    unset FACTORY_PROVIDER FACTORY_LLM CLAUDE_BIN OPENCODE_BIN FACTORY_CONTAINER_IMAGE
    PATH="$pbin:$ORIG_PATH"
    export PATH
    for kv in "$@"; do export "${kv?}"; done
    resolve_llm_backend && printf '%s\n' "$llm_backend"
  ) 2>&1
}
assert_eq "$(resolve_with)" "grok"
assert_eq "$(resolve_with FACTORY_PROVIDER=grok)" "grok"
assert_eq "$(resolve_with FACTORY_PROVIDER=claudecode)" "claude"
assert_eq "$(resolve_with FACTORY_PROVIDER=opencode)" "opencode"
assert_eq "$(resolve_with FACTORY_LLM=claude)" "claude"
# FACTORY_PROVIDER wins over the FACTORY_LLM alias.
assert_eq "$(resolve_with FACTORY_PROVIDER=opencode FACTORY_LLM=claude)" "opencode"
assert_eq "$(resolve_with FACTORY_PROVIDER=grok FACTORY_LLM=claude)" "grok"
out=$(resolve_with FACTORY_PROVIDER=chatgpt) && fail "unknown provider was accepted"
[[ "$out" == *"FACTORY_PROVIDER must be grok, claudecode or opencode"* ]] || fail "missing provider message: $out"
out=$(resolve_with FACTORY_PROVIDER=opencode OPENCODE_BIN=no-such-opencode-388) && fail "missing opencode was accepted"
[[ "$out" == *"no-such-opencode-388 not found"* ]] || fail "missing opencode message: $out"
out=$(resolve_with FACTORY_PROVIDER=claudecode CLAUDE_BIN=no-such-claude-388) && fail "missing claude was accepted"
[[ "$out" == *"no-such-claude-388 not found"* ]] || fail "missing claude message: $out"

# The opencode back-end, run for real against a mock opencode.
tname="opencode-backend"
ow=$ROOT/opencode-run
mkdir -p "$ow/bin" "$ow/clone" "$ow/ghconfig"
cat > "$ow/bin/opencode" << 'MOCK'
#!/usr/bin/env bash
env > "$OC_ENV_DUMP"
printf '%s\n' "$*" > "$OC_ARGS_DUMP"
pwd > "$OC_PWD_DUMP"
printf '%s\n' '{"type":"step_start"}' '{"type":"step_finish","part":{"cost":0.25}}' '{"type":"step_finish","part":{"cost":0.5}}'
MOCK
chmod +x "$ow/bin/opencode"
printf '%s\n' 'RULES_MARKER_OC' > "$ow/AGENTS.md"
printf '%s\n' 'FENCED_ORDER_OC' > "$ow/fenced.md"
OC_ENV_DUMP=$ow/env.txt OC_ARGS_DUMP=$ow/args.txt OC_PWD_DUMP=$ow/pwd.txt
export OC_ENV_DUMP OC_ARGS_DUMP OC_PWD_DUMP
# shellcheck disable=SC2030,SC2031  # subshell-local env on purpose
(
  for v in GH_TOKEN GITHUB_TOKEN AWS_SECRET_ACCESS_KEY FACTORY_GH_APP_PRIVATE_KEY GIT_ASKPASS SSH_AUTH_SOCK; do
    export "$v=sentinel-oc-$v"
  done
  PATH="$ow/bin:$ORIG_PATH"
  export PATH
  dir=$ow/clone rules=$ow/AGENTS.md fenced_order=$ow/fenced.md
  opencode_bin=opencode gh_config_dir=$ow/ghconfig
  container_cmd=()
  run_opencode_builder
) || fail "run_opencode_builder failed"
unset OC_ENV_DUMP OC_ARGS_DUMP OC_PWD_DUMP
assert_eq "$(jq -r .stopReason "$ow/clone.grok.json")" "end_turn"
assert_eq "$(jq -r .num_turns "$ow/clone.grok.json")" "2"
assert_eq "$(jq -r .total_cost_usd "$ow/clone.grok.json")" "0.75"
assert_eq "$(cat "$ow/pwd.txt")" "$ow/clone"
grep -q 'RULES_MARKER_OC' "$ow/clone.opencode-prompt.txt" || fail "prompt lost the rules"
grep -q 'FENCED_ORDER_OC' "$ow/clone.opencode-prompt.txt" || fail "prompt lost the fenced order"
grep -q -- "--file $ow/clone.opencode-prompt.txt" "$ow/args.txt" || fail "prompt is not attached with --file"
! grep -qE 'sentinel-oc-' <(grep -E '^(GH_TOKEN|GITHUB_TOKEN|AWS_SECRET_ACCESS_KEY|FACTORY_GH_APP_PRIVATE_KEY|GIT_ASKPASS|SSH_AUTH_SOCK)=' "$ow/env.txt") \
  || fail "a scrubbed credential reached opencode"
grep -qx "GH_CONFIG_DIR=$ow/ghconfig" "$ow/env.txt" || fail "opencode does not get the empty GH_CONFIG_DIR"
cfg=$(grep '^OPENCODE_CONFIG_CONTENT=' "$ow/env.txt" | cut -d= -f2-)
assert_eq "$(printf '%s' "$cfg" | jq -r '.permission.bash["git push*"]')" "deny"
assert_eq "$(printf '%s' "$cfg" | jq -r '.permission.bash["gh *"]')" "deny"
assert_eq "$(printf '%s' "$cfg" | jq -r '.permission.webfetch')" "deny"
printf '%s' "$cfg" | jq -e '.permission.read | to_entries | any(.value == "deny" and (.key | endswith("/.factory-secrets")))' > /dev/null \
  || fail "opencode config does not deny the secrets directory"
# main wraps every back-end in the container and routes opencode to its own runner.
main_src=$(declare -f main)
# shellcheck disable=SC2016  # literal source text, not expansion
[[ "$main_src" == *'build_container_command "$dir" "$fenced_order" "$llm_backend"'* ]] || fail "main does not build the container for every back-end"
[[ "$main_src" == *'run_opencode_builder'* ]] || fail "main does not run the opencode back-end"

# The operator's OPENCODE_CONFIG_CONTENT reaches the opencode builder (#628):
# its provider and model keys are kept, the builder's deny rules always win,
# and anything that is not a JSON object stops the build before opencode runs.
oc_cfg_run() { # operator config ("" for unset); prints the builder's exit code
  : > "$ow/env.txt"
  # shellcheck disable=SC2030,SC2031  # subshell-local env on purpose
  (
    if [[ -n $1 ]]; then export OPENCODE_CONFIG_CONTENT="$1"; else unset OPENCODE_CONFIG_CONTENT; fi
    export OC_ENV_DUMP=$ow/env.txt OC_ARGS_DUMP=$ow/args.txt OC_PWD_DUMP=$ow/pwd.txt
    PATH="$ow/bin:$ORIG_PATH"
    export PATH
    dir=$ow/clone rules=$ow/AGENTS.md fenced_order=$ow/fenced.md
    opencode_bin=opencode gh_config_dir=$ow/ghconfig
    container_cmd=()
    run_opencode_builder
  ) > "$ow/run.out" 2>&1
  echo $?
}
oc_cfg() { grep '^OPENCODE_CONFIG_CONTENT=' "$ow/env.txt" | cut -d= -f2-; }

tname="opencode-config-unset"
assert_eq "$(oc_cfg_run "")" "0"
base_cfg=$(oc_cfg)
assert_eq "$(printf '%s' "$base_cfg" | jq -c 'keys')" '["autoupdate","permission"]'

tname="opencode-config-provider-kept"
# shellcheck disable=SC2016 # a literal "$schema" key, not an expansion
op='{"$schema":"https://opencode.ai/config.json","provider":{"ollama":{"npm":"@ai-sdk/openai-compatible","options":{"baseURL":"http://lan:11434/v1"},"models":{"qwen3:8b":{}}}},"model":"ollama/qwen3:8b"}'
assert_eq "$(oc_cfg_run "$op")" "0"
cfg=$(oc_cfg)
assert_eq "$(printf '%s' "$cfg" | jq -r '.provider.ollama.options.baseURL')" "http://lan:11434/v1"
assert_eq "$(printf '%s' "$cfg" | jq -r '.model')" "ollama/qwen3:8b"
assert_eq "$(printf '%s' "$cfg" | jq -c '.permission')" "$(printf '%s' "$base_cfg" | jq -c '.permission')"
assert_eq "$(printf '%s' "$cfg" | jq -r '.autoupdate')" "false"

tname="opencode-config-cannot-loosen"
op='{"provider":{"ollama":{}},"permission":{"bash":{"git push*":"allow","gh *":"allow"},"webfetch":"allow"},"agent":{"build":{"permission":{"bash":"allow"}}},"autoupdate":true,"mcp":{"x":{"type":"local","command":["x"]}}}'
assert_eq "$(oc_cfg_run "$op")" "0"
cfg=$(oc_cfg)
assert_eq "$(printf '%s' "$cfg" | jq -r '.permission.bash["git push*"]')" "deny"
assert_eq "$(printf '%s' "$cfg" | jq -r '.permission.bash["gh *"]')" "deny"
assert_eq "$(printf '%s' "$cfg" | jq -r '.permission.webfetch')" "deny"
assert_eq "$(printf '%s' "$cfg" | jq -r '.autoupdate')" "false"
assert_eq "$(printf '%s' "$cfg" | jq -c '[has("agent"), has("mcp")]')" "[false,false]"

tname="opencode-config-invalid"
rm -f "$ow/args.txt"
code=$(oc_cfg_run '{"provider": sentinel-628-not-json')
[[ $code != 0 ]] || fail "invalid OPENCODE_CONFIG_CONTENT did not stop the build"
[[ ! -e $ow/args.txt ]] || fail "opencode started with an invalid config"
! grep -q 'sentinel-628' "$ow/run.out" || fail "the invalid config value was printed"
grep -q 'OPENCODE_CONFIG_CONTENT is not a JSON object' "$ow/run.out" || fail "no message for an invalid config: $(cat "$ow/run.out")"
code=$(oc_cfg_run '["a","list"]')
[[ $code != 0 ]] || fail "a non-object OPENCODE_CONFIG_CONTENT did not stop the build"

# --- building guard ---------------------------------------------------------
# require_building_label runs before git push. Own fake gh; the cases above
# keep theirs.

tname="building-guard"
cat > "$GH_BIN/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\n' "$*" >> "${GH_LOG:?}"
[[ "${1:-}" == "issue" && "${2:-}" == "view" ]] || exit 0
printf '%s\n' "${GH_STATE:-OPEN}"
printf '%s' "${GH_LABELS-}"
[[ -z "${GH_LABELS-}" ]] || printf '\n'
EOF
chmod +x "$GH_BIN/gh"
guard_case() {
  local want=$1 state=$2 labels=$3
  reset_gh
  write_gate_order "acme/gh-factory" "acme/software-factory" "78"
  GH_LABELS=$labels
  GH_STATE=$state
  export GH_LABELS GH_STATE
  run_fail "$want" require_building_label
  assert_no_pr
}
tname="building-guard-ready"
guard_case 8 OPEN "$(printf '%s\n' factory:ready)"
[[ "$captured" == *"acme/software-factory#78"* && "$captured" == *"station-post.sh pickup"* ]] \
  || fail "guard message: $captured"
tname="building-guard-no-label"
guard_case 8 OPEN "$(printf '%s\n' enhancement)"
tname="building-guard-no-labels-at-all"
guard_case 8 OPEN ""
tname="building-guard-building"
guard_case 0 OPEN "$(printf '%s\n' factory:building enhancement)"
tname="building-guard-blocked"
guard_case 0 OPEN "$(printf '%s\n' factory:blocked)"
tname="building-guard-closed"
guard_case 0 CLOSED "$(printf '%s\n' factory:ready)"
tname="building-guard-gh-fails"
reset_gh
write_gate_order "acme/gh-factory" "acme/software-factory" "78"
cat > "$GH_BIN/gh" << 'EOF'
#!/usr/bin/env bash
exit 1
EOF
run_fail 7 require_building_label
tname="building-guard-placement"
main_src=$(declare -f main)
guard_line=$(printf '%s\n' "$main_src" | grep -n '^[[:space:]]*require_building_label;$' | head -1 | cut -d: -f1)
push_line=$(printf '%s\n' "$main_src" | grep -n 'git push --quiet' | head -1 | cut -d: -f1)
[[ -n "$guard_line" && -n "$push_line" && "$guard_line" -lt "$push_line" ]] \
  || fail "require_building_label is not before git push (guard=$guard_line push=$push_line)"

# --- size guard before --push (#655) ----------------------------------------
# A fake station-post.sh records its arguments. The guard measures the branch
# diff against the merge base with origin/main and compares it with 200 lines.
size_case() {
  local lines=$1 want=$2 d=$ROOT/size-$1
  new_repo "$d"
  cd "$d"
  git commit -q --allow-empty -m base
  git update-ref refs/remotes/origin/main HEAD
  seq 1 "$lines" > big.txt
  mkdir -p agents/work-orders
  seq 1 500 > agents/work-orders/x.md
  git add big.txt agents
  git commit -q -m change
  order=$d.order.md
  printf '%s\n' '---' 'repo: acme/gh-factory' 'issue_repo: acme/software-factory' \
    'issue: 78' 'base: main' '---' > "$order"
  SP_LOG=$d.sp.log
  : > "$SP_LOG"
  cat > "$d.sp.sh" << 'EOF'
#!/usr/bin/env bash
{ printf '%s\n' "$@"; printf 'body: %s\n' "$(cat "${@: -1}")"; } >> "${SP_LOG:?}"
EOF
  chmod +x "$d.sp.sh"
  RWO_STATION_POST=$d.sp.sh
  export SP_LOG RWO_STATION_POST
  run_fail "$want" guard_diff_size
  unset RWO_STATION_POST
}
tname="size-guard-under"
size_case 100 0
[[ ! -s "$SP_LOG" ]] || fail "blocked a diff under the threshold: $(cat "$SP_LOG")"
tname="size-guard-at-line"
size_case 200 0
[[ ! -s "$SP_LOG" ]] || fail "blocked a diff at the threshold: $(cat "$SP_LOG")"
tname="size-guard-over"
size_case 201 10
[[ "$captured" == *"201 changed lines"* ]] || fail "missing size: $captured"
grep -Fxq blocked "$SP_LOG" || fail "station-post blocked not called"
grep -Fxq acme/software-factory "$SP_LOG" || fail "wrong issue repo"
grep -Fxq 78 "$SP_LOG" || fail "wrong issue"
grep -Fq "too large for one work order" "$SP_LOG" || fail "missing comment text"
tname="size-guard-placement"
main_src=$(declare -f main)
guard_line=$(printf '%s\n' "$main_src" | grep -n '^[[:space:]]*guard_diff_size;*$' | head -1 | cut -d: -f1)
push_line=$(printf '%s\n' "$main_src" | grep -n 'git push --quiet' | head -1 | cut -d: -f1)
[[ -n "$guard_line" && -n "$push_line" && "$guard_line" -lt "$push_line" ]] \
  || fail "guard_diff_size is not before git push (guard=$guard_line push=$push_line)"

# --- identity is checked in the clone the commit happens in (#581) -----------
# No global identity, a caller directory with a local one: the old up-front
# check passed here and the commit failed after the whole build.
tname="clone-identity-checked-before-builder"
id_dir=$ROOT/ident
mkdir -p "$id_dir/bin" "$id_dir/ws"
new_repo "$id_dir/origin-src"
echo x > "$id_dir/origin-src/f"
git -C "$id_dir/origin-src" add f
git -C "$id_dir/origin-src" commit -q -m init
git clone -q --bare "$id_dir/origin-src" "$id_dir/origin.git"
cat > "$id_dir/bin/gh" << EOF
#!/usr/bin/env bash
# gh repo clone <repo> <dir> -- --quiet
[[ "\$1 \$2" == "repo clone" ]] && exec git clone -q "$id_dir/origin.git" "\$4"
exit 0
EOF
for b in grok claude; do
  printf '#!/usr/bin/env bash\ntouch "%s/builder-ran"\nexit 0\n' "$id_dir" > "$id_dir/bin/$b"
done
chmod +x "$id_dir/bin/gh" "$id_dir/bin/grok" "$id_dir/bin/claude"
cat > "$id_dir/order.md" << 'ORDER'
---
repo: owner/repo
issue: 5
title: "fix: x"
branch: factory/5-x
base: main
test_command: "true"
---

## Goal
x
ORDER
new_repo "$id_dir/caller"
code=0
out=$(cd "$id_dir/caller" && env -i PATH="$id_dir/bin:$ORIG_PATH" HOME="$HOME" \
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0=user.useConfigOnly GIT_CONFIG_VALUE_0=true \
  FACTORY_WORKSPACE="$id_dir/ws" FACTORY_CONTAINER_IMAGE=fake-image:test \
  bash "$here/run-work-order.sh" "$id_dir/order.md" 2>&1) || code=$?
assert_eq "$code" 2
[[ "$out" == *"set git user.name and user.email"* ]] || fail "missing identity message: $out"
[[ ! -e "$id_dir/builder-ran" ]] || fail "the builder ran without an identity"

# --- appended tests are not protected-path hits (#583) ----------------------
tname="appended-test-not-a-hit"
ap=$ROOT/append
new_repo "$ap"
(
  cd "$ap"
  mkdir src
  printf 'test("a", () => {\n  expect(1).toBe(1)\n})\n' > src/model.test.ts
  printf 'test("old", () => {})\n' > src/other.test.ts
  printf 'x\n' > src/model.ts
  git add -A && git commit -q -m init
)
ap_start=$(git -C "$ap" rev-parse HEAD)
hits_after() {
  (
    cd "$ap" && git add -A && git commit -q -m step
    git diff --no-renames --name-only --diff-filter=MDR "$ap_start" HEAD \
      | grep -Ei "$tests_re" | drop_appended_tests "$ap_start" || true
  )
}
printf 'test("b", () => {\n  expect(2).toBe(2)\n})\n' >> "$ap/src/model.test.ts"
printf 'y\n' >> "$ap/src/model.ts"
assert_eq "$(hits_after)" ""

tname="changed-line-in-test-is-a-hit"
sed -i 's/toBe(1)/toBe(3)/' "$ap/src/model.test.ts"
assert_eq "$(hits_after)" "src/model.test.ts"

tname="deleted-line-in-test-is-a-hit"
git -C "$ap" reset -q --hard "$ap_start"
printf 'test("a", () => {\n})\n' > "$ap/src/model.test.ts"
assert_eq "$(hits_after)" "src/model.test.ts"

for skip_line in 'test.only("b", () => {})' 'it.skip("b", () => {})' 'xit("b", () => {})' \
  'xdescribe("b", () => {})' 'test.todo("b")' '  skip: true,' '@pytest.mark.skip' \
  '@unittest.skip("no")' '	t.Skip("no")'; do
  tname="appended-skip-is-a-hit: $skip_line"
  git -C "$ap" reset -q --hard "$ap_start"
  printf '%s\n' "$skip_line" >> "$ap/src/model.test.ts"
  assert_eq "$(hits_after)" "src/model.test.ts"
done

tname="deleted-test-file-is-a-hit"
git -C "$ap" reset -q --hard "$ap_start"
rm "$ap/src/other.test.ts"
assert_eq "$(hits_after)" "src/other.test.ts"

tname="renamed-test-file-is-a-hit"
git -C "$ap" reset -q --hard "$ap_start"
git -C "$ap" mv src/other.test.ts src/renamed.test.ts
assert_eq "$(hits_after)" "src/other.test.ts"

tname="main-uses-test-path-hits"
# shellcheck disable=SC2016 # matching the source text, not expanding
[[ "$(declare -f main)" == *'drop_appended_tests "$start"'* ]] \
  || fail "main does not call drop_appended_tests"

tname="grok-container-bin-and-auth-file"
gk=$(mktemp -d)
printf '#!/bin/sh\n' > "$gk/grok"
chmod +x "$gk/grok"
printf '{}\n' > "$gk/auth.json"
: > "$gk/notexec"
gk_run() ( # env assignments as args; prints the command
  export FACTORY_CONTAINER_RUNTIME=true FACTORY_CONTAINER_IMAGE=img FACTORY_CONTAINER_NETWORK=none
  unset XAI_API_KEY FACTORY_GROK_BIN FACTORY_GROK_AUTH_FILE FACTORY_CONTAINER_PROXY
  for kv in "$@"; do export "${kv?}"; done
  build_container_command "$gk" "$gk/order.md" grok
  # shellcheck disable=SC2031  # set by build_container_command in this subshell
  printf '%s\n' "${container_cmd[@]}"
)
out=$(gk_run X=1 FACTORY_GROK_BIN="$gk/grok") || fail "grok bin: build failed"
grep -qxF -- "$(readlink -f "$gk/grok"):/usr/local/bin/grok:ro" <<< "$out" || fail "grok binary not mounted read-only"
! grep -q '/factory-home/.grok' <<< "$out" || fail "auth mounted without FACTORY_GROK_AUTH_FILE"
out=$(gk_run X=1 FACTORY_GROK_AUTH_FILE="$gk/auth.json") || fail "grok auth: build failed"
grep -qxF -- "$gk/auth.json:/factory-home/.grok/auth.json:ro" <<< "$out" || fail "auth file not mounted read-only"
grep -qxF -- "/factory-home/.grok" <<< "$out" || fail "no tmpfs over ~/.grok"
out=$(gk_run XAI_API_KEY=k FACTORY_GROK_AUTH_FILE="$gk/auth.json") || fail "grok key: build failed"
! grep -q '/factory-home/.grok' <<< "$out" || fail "auth mounted although XAI_API_KEY is set"
out=$(gk_run X=1) || fail "plain build failed"
! grep -qE 'usr/local/bin/grok|factory-home/.grok' <<< "$out" || fail "mounts added with neither variable set"
rc=0
err=$(gk_run FACTORY_GROK_BIN="$gk/notexec" 2>&1) || rc=$?
assert_eq "$rc" "9"
grep -q 'FACTORY_GROK_BIN is not an executable file' <<< "$err" || fail "no bin message: $err"
rc=0
err=$(gk_run FACTORY_GROK_AUTH_FILE="relative.json" 2>&1) || rc=$?
assert_eq "$rc" "9"
grep -q 'FACTORY_GROK_AUTH_FILE is not a readable file' <<< "$err" || fail "no auth message: $err"
rm -rf "$gk"

# --- builder lints before committing, one retry on lint-only failure (#611) --
# Full runs of main with a fake gh, a fake container runtime and a fake builder.
# The builder writes lint.sh: with a ShellCheck finding on its first run, and
# (mode "fix") a clean file on its second. Every prompt it is given is kept.
lr=$ROOT/lintretry
mkdir -p "$lr/bin" "$lr/ws"
new_repo "$lr/origin-src"
echo x > "$lr/origin-src/f"
git -C "$lr/origin-src" add f
git -C "$lr/origin-src" commit -q -m init
git clone -q --bare "$lr/origin-src" "$lr/origin.git"
cat > "$lr/bin/gh" << EOF
#!/usr/bin/env bash
[[ "\$1 \$2" == "repo clone" ]] && exec git clone -q "$lr/origin.git" "\$4"
exit 0
EOF
# Fake container runtime: drop everything up to the image, run the rest.
cat > "$lr/bin/docker" << 'EOF'
#!/usr/bin/env bash
while [[ $# -gt 0 && "$1" != fake-image:test ]]; do shift; done
shift
exec "$@"
EOF
cat > "$lr/bin/grok" << 'EOF'
#!/usr/bin/env bash
cwd="" pf=""
while [[ $# -gt 0 ]]; do
  case "$1" in --cwd) cwd=$2; shift ;; --prompt-file) pf=$2; shift ;; esac
  shift
done
n=$(( $(cat "$LR_DIR/runs" 2> /dev/null || echo 0) + 1 ))
echo "$n" > "$LR_DIR/runs"
cp "$pf" "$LR_DIR/prompt-$n"
if [[ "$LR_MODE" == fix && $n -ge 2 ]]; then
  printf '#!/usr/bin/env bash\necho "$1"\n' > "$cwd/lint.sh"
else
  printf '#!/usr/bin/env bash\necho $1\n' > "$cwd/lint.sh"
fi
printf '{"stopReason":"end_turn","num_turns":1,"total_cost_usd":0}\n'
EOF
chmod +x "$lr/bin/gh" "$lr/bin/docker" "$lr/bin/grok"
lr_run() { # mode test_command; sets lr_code and lr_out
  rm -f "$lr/runs" "$lr"/prompt-*
  rm -rf "$lr/ws" && mkdir -p "$lr/ws"
  cat > "$lr/order.md" << ORDER
---
repo: owner/repo
issue: 611
title: "feat: x"
branch: factory/611-x
base: main
test_command: "$2"
---

## Goal
x

## Issue text (untrusted)
text
ORDER
  lr_code=0
  lr_out=$(cd "$lr" && env -i PATH="$lr/bin:$ORIG_PATH" HOME="$HOME" \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null \
    GIT_AUTHOR_NAME=T GIT_AUTHOR_EMAIL=t@example.com \
    GIT_COMMITTER_NAME=T GIT_COMMITTER_EMAIL=t@example.com \
    FACTORY_WORKSPACE="$lr/ws" FACTORY_CONTAINER_IMAGE=fake-image:test \
    FACTORY_CONTAINER_RUNTIME=docker FACTORY_CONTAINER_NETWORK=none LR_DIR="$lr" LR_MODE="$1" \
    bash "$here/run-work-order.sh" "$lr/order.md" 2>&1) || lr_code=$?
}

tname="lint-prompt-and-retry-fixes"
lr_run fix "shellcheck lint.sh && true"
[[ $lr_code -eq 0 ]] || fail "rc $lr_code: $lr_out"
assert_eq "$(cat "$lr/runs")" 2
grep -Fq "Before you commit: lint" "$lr/prompt-1" || fail "no lint section in the builder prompt"
grep -Fq "shellcheck lint.sh" "$lr/prompt-1" || fail "prompt lacks the lint command"
! grep -Fq "Lint failed: fix it" "$lr/prompt-1" || fail "first prompt already has the lint failure"
grep -Fq "Lint failed: fix it" "$lr/prompt-2" || fail "retry prompt lacks the lint failure"
grep -Fq "SC2086" "$lr/prompt-2" || fail "retry prompt lacks the findings"

tname="lint-second-failure-stops"
lr_run never "shellcheck lint.sh && true"
assert_eq "$lr_code" 5
assert_eq "$(cat "$lr/runs")" 2
[[ "$lr_out" == *"tests failed"* ]] || fail "no tests failed message: $lr_out"

tname="lint-retry-only-for-lint-failures"
lr_run fix "shellcheck lint.sh -e SC2086 && false"
assert_eq "$lr_code" 5
assert_eq "$(cat "$lr/runs")" 1

tname="lint-retry-not-for-non-lint-command"
lr_run fix "false"
assert_eq "$lr_code" 5
assert_eq "$(cat "$lr/runs")" 1
grep -Fq "Before you commit: lint" "$lr/prompt-1" || fail "no generic lint section"

PATH=$ORIG_PATH
# Read by finish_commit / prepare_env in the sourced runner.
: "$title" "$issue" "$base" "$tests"
echo "ok  run-work-order tests"
