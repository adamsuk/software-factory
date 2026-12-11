#!/usr/bin/env bash
# Behaviour tests for scripts/factory-pr-metrics.sh.
# A fake gh is the only gh on PATH. This file never calls the real gh.
set -euo pipefail

tname=startup

fail() {
  printf 'FAIL (%s): %s\n' "$tname" "$*" >&2
  if [[ -n "${stdout_file:-}" && -f "$stdout_file" ]]; then
    printf '%s\n' '--- stdout ---' >&2
    cat "$stdout_file" >&2 || true
  fi
  if [[ -n "${stderr_file:-}" && -f "$stderr_file" ]]; then
    printf '%s\n' '--- stderr ---' >&2
    cat "$stderr_file" >&2 || true
  fi
  if [[ -n "${log:-}" && -f "$log" ]]; then
    printf '%s\n' '--- gh log ---' >&2
    cat "$log" >&2 || true
  fi
  exit 1
}

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
metrics=$here/factory-pr-metrics.sh

[[ -x "$metrics" ]] || fail "factory-pr-metrics.sh is not executable"
[[ -x "$here/test-factory-pr-metrics.sh" ]] || fail "test-factory-pr-metrics.sh is not executable"
read -r shebang < "$metrics"
[[ "$shebang" == "#!/usr/bin/env bash" ]] || fail "metrics shebang is [$shebang]"
read -r shebang < "$here/test-factory-pr-metrics.sh"
[[ "$shebang" == "#!/usr/bin/env bash" ]] || fail "test shebang is [$shebang]"

root=$(mktemp -d)
trap 'rm -rf "$root"' EXIT
bin=$root/bin
log=$root/gh.log
all_json=$root/all.json
open_json=$root/open.json
actor_json=$root/actor.json
actor_log=$root/gh-actor.log
stdout_file=$root/stdout.txt
stderr_file=$root/stderr.txt
expected_file=$root/expected.txt
expected_log=$root/expected-log.txt
mkdir -p "$bin"

cat > "$bin/gh" << 'EOF'
#!/usr/bin/env bash
set -euo pipefail

# Batched issue-comment read (user.type). Not written to GH_LOG: existing
# cases assert that log is exactly the two `gh pr list` calls. Recorded in
# GH_ACTOR_LOG instead. The default body is an empty list, so a login that
# is not already a bot stays human when a case does not set a Bot fixture.
if [[ "${1:-}" == api ]]; then
  if [[ -n "${GH_ACTOR_LOG:-}" ]]; then
    {
      printf '%s\n' "$@"
      printf '%s\n' '---'
    } >> "$GH_ACTOR_LOG"
  fi
  code=${GH_ACTOR_STATUS:-0}
  [[ "$code" == 0 ]] || exit "$code"
  if [[ -n "${GH_ACTOR_JSON:-}" ]]; then
    cat "$GH_ACTOR_JSON"
  else
    printf '%s\n' '[]'
  fi
  exit 0
fi

{
  printf '%s\n' "$@"
  printf '%s\n' '---'
} >> "${GH_LOG:?}"

if [[ "${1:-}" != pr || "${2:-}" != list ]]; then
  exit 99
fi

state=""
prev=""
for arg in "$@"; do
  if [[ "$prev" == "--state" ]]; then
    state=$arg
  fi
  prev=$arg
done

if [[ "$state" == all ]]; then
  code=${GH_ALL_STATUS:-0}
  if [[ "$code" != 0 ]]; then
    exit "$code"
  fi
  cat "${GH_ALL_JSON:?}"
  exit 0
fi

if [[ "$state" == open ]]; then
  code=${GH_OPEN_STATUS:-0}
  if [[ "$code" != 0 ]]; then
    exit "$code"
  fi
  cat "${GH_OPEN_JSON:?}"
  exit 0
fi

exit 99
EOF
chmod +x "$bin/gh"

link_tool() {
  local name=$1
  local src
  src=$(command -v "$name") || fail "required tool not found: ${name}"
  ln -s "$src" "$bin/$name"
}

link_tool bash
link_tool python3
link_tool date
link_tool mktemp
link_tool rm
link_tool cat
link_tool grep
link_tool cmp

# Fake gh is the only gh. Drop every other directory so a later real gh is gone.
PATH=$bin
export PATH
hash -r

# The fake gh reads these. They are not expanded in this file.
# shellcheck disable=SC2034
printf '%s\n' '[]' > "$actor_json"
: > "$actor_log"
export GH_LOG="$log" \
  GH_ALL_JSON="$all_json" \
  GH_OPEN_JSON="$open_json" \
  GH_ACTOR_JSON="$actor_json" \
  GH_ACTOR_LOG="$actor_log" \
  GH_ALL_STATUS=0 \
  GH_OPEN_STATUS=0 \
  GH_ACTOR_STATUS=0

tname=path
[[ "$(command -v gh)" == "$bin/gh" ]] || fail "gh is not the fake"
gh_count=0
while IFS= read -r _; do
  gh_count=$((gh_count + 1))
done < <(type -ap gh)
[[ "$gh_count" -eq 1 ]] || fail "expected one gh on PATH, found ${gh_count}"

prepare() {
  : > "$log"
  : > "$actor_log"
  printf '%s\n' '[]' > "$all_json"
  printf '%s\n' '[]' > "$open_json"
  printf '%s\n' '[]' > "$actor_json"
  GH_ALL_STATUS=0
  GH_OPEN_STATUS=0
  GH_ACTOR_STATUS=0
  export GH_ALL_STATUS GH_OPEN_STATUS GH_ACTOR_STATUS
}

run_script() {
  : > "$log"
  : > "$actor_log"
  status=0
  "$metrics" "$@" >"$stdout_file" 2>"$stderr_file" || status=$?
  # The per-author and wait/review rows have their own cases below. Move them
  # aside so the older full-output assertions keep comparing the overall rows.
  split_rows_file=$root/split-rows.txt
  : > "$split_rows_file"
  if [[ -s "$stdout_file" ]]; then
    grep -E '^\| (time to first human review (agent|human) |wait before |time in human review )' \
      "$stdout_file" > "$split_rows_file" || true
    grep -v -E '^\| (time to first human review (agent|human) |wait before |time in human review )' \
      "$stdout_file" > "$stdout_file.main" || true
    cat "$stdout_file.main" > "$stdout_file"
  fi
}

assert_status() {
  [[ "$status" -eq "$1" ]] || fail "expected exit $1, got ${status}"
}

assert_empty() {
  [[ ! -s "$1" ]] || fail "$2 is not empty"
}

assert_same() {
  if ! cmp -s "$1" "$2"; then
    printf '%s\n' '--- expected ---' >&2
    cat "$2" >&2 || true
    printf '%s\n' '--- got ---' >&2
    cat "$1" >&2 || true
    fail "$3 mismatch"
  fi
}

assert_no_mutations() {
  if grep -E -x -q 'edit|merge|create|ready' "$log"; then
    fail "gh log has a mutating subcommand"
  fi
  if [[ -f "$actor_log" ]] && grep -E -x -q 'edit|merge|create|ready' "$actor_log"; then
    fail "gh actor log has a mutating subcommand"
  fi
}

write_report() {
  local dest=$1
  local repo_name=$2
  local since_day=$3
  local until_day=$4
  local cost=$5
  local ftg=$6
  local fix=$7
  local rounds=$8
  local open_n=$9
  # Existing callers omit these. Their fixtures have no createdAt, so the
  # opened-in-window cohort is empty: median n/a, sample 0, omitted 0.
  # p75 defaults to the median. That matches an empty cohort (both n/a) and
  # a one-pull-request sample (nearest rank is the only value). A sample of
  # two or more must pass p75: nearest rank is not the median. over-24h
  # defaults to 0; none of the older fixtures exceed 24 hours.
  local median=${10:-n/a}
  local sample=${11:-0}
  local omitted=${12:-0}
  local p75=${13:-"$median"}
  local over24=${14:-0}
  {
    printf '%s\n' "# Factory pull request metrics"
    printf '%s\n' "repo: ${repo_name}"
    printf '%s\n' "since: ${since_day}"
    printf '%s\n' "until: ${until_day}"
    printf '\n'
    printf '%s\n' "| metric | value |"
    printf '%s\n' "| --- | --- |"
    printf '%s\n' "| grok cost usd | ${cost} |"
    printf '%s\n' "| first-time-green | ${ftg} |"
    printf '%s\n' "| fix attempts | ${fix} |"
    printf '%s\n' "| review rounds | ${rounds} |"
    printf '%s\n' "| open agent prs | ${open_n} |"
    printf '%s\n' "| time to first human review hours | ${median} |"
    printf '%s\n' "| time to first human review p75 hours | ${p75} |"
    printf '%s\n' "| time to first human review over 24h | ${over24} |"
    printf '%s\n' "| time to first human review sample | ${sample} |"
    printf '%s\n' "| time to first human review omitted | ${omitted} |"
  } > "$dest"
}

write_all_call() {
  local dest=$1
  local repo_name=$2
  local since_day=$3
  {
    printf '%s\n' pr
    printf '%s\n' list
    printf '%s\n' --repo
    printf '%s\n' "$repo_name"
    printf '%s\n' --state
    printf '%s\n' all
    printf '%s\n' --limit
    printf '%s\n' 200
    printf '%s\n' --search
    printf '%s\n' "updated:>=${since_day}"
    printf '%s\n' --json
    printf '%s\n' number,body,state,headRefName,updatedAt,reviews,createdAt,comments,author
    printf '%s\n' ---
  } > "$dest"
}

append_open_call() {
  local dest=$1
  local repo_name=$2
  {
    printf '%s\n' pr
    printf '%s\n' list
    printf '%s\n' --repo
    printf '%s\n' "$repo_name"
    printf '%s\n' --state
    printf '%s\n' open
    printf '%s\n' --limit
    printf '%s\n' 200
    printf '%s\n' --json
    printf '%s\n' number,headRefName
    printf '%s\n' ---
  } >> "$dest"
}

write_actor_call() {
  local dest=$1
  local repo_name=$2
  local since_day=$3
  {
    printf '%s\n' api
    printf '%s\n' --paginate
    printf '%s\n' "/repos/${repo_name}/issues/comments?since=${since_day}T00:00:00Z&per_page=100"
    printf '%s\n' ---
  } > "$dest"
}

write_n_items() {
  python3 - "$1" "$2" << 'PY'
import json
import sys

path, count = sys.argv[1], int(sys.argv[2])
with open(path, "w", encoding="utf-8") as handle:
    json.dump([{}] * count, handle)
    handle.write("\n")
PY
}

default_repo=acme/software-factory
default_since=2026-10-20
default_until=2026-10-27

expect_usage() {
  tname=$1
  shift
  prepare
  run_script "$@"
  assert_status 2
  assert_empty "$stdout_file" stdout
  assert_empty "$stderr_file" stderr
  assert_empty "$log" "gh log"
}

# --- usage: exit 2, no gh, no stdout ---------------------------------------

expect_usage missing-all
expect_usage missing-until --repo "$default_repo" --since "$default_since"
expect_usage missing-since --repo "$default_repo" --until "$default_until"
expect_usage missing-repo --since "$default_since" --until "$default_until"
expect_usage missing-value --repo "$default_repo" --since "$default_since" --until
expect_usage case-4-bad-repo --repo nope --since "$default_since" --until "$default_until"
expect_usage bad-day --repo "$default_repo" --since 2026-02-31 --until "$default_until"
expect_usage non-leap --repo "$default_repo" --since 2026-02-29 --until "$default_until"
expect_usage short-day --repo "$default_repo" --since 2026-10-2 --until "$default_until"
expect_usage slashes --repo "$default_repo" --since 2026/10/20 --until "$default_until"
expect_usage equal-dates --repo "$default_repo" --since "$default_since" --until "$default_since"
expect_usage reversed-dates --repo "$default_repo" --since "$default_until" --until "$default_since"
expect_usage two-slashes --repo a/b/c --since "$default_since" --until "$default_until"
expect_usage extra-arg --repo "$default_repo" --since "$default_since" --until "$default_until" extra
expect_usage duplicate-repo \
  --repo "$default_repo" --since "$default_since" --until "$default_until" --repo "$default_repo"

# --- empty lists, reordered flags, real leap day ----------------------------

tname=empty-leap
prepare
run_script --until 2024-03-01 --repo "$default_repo" --since 2024-02-29
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" 2024-02-29 2024-03-01 0.00 n/a 0 0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" 2024-02-29
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- case 1 -----------------------------------------------------------------

tname=case-1
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
body_10 = "\n".join([
    "attempt: 1",
    "test_command: shellcheck scripts/*.sh",
    "tests: pass",
    "api_equiv_usd: 1.05",
    "num_turns: 12",
])
body_11 = "\n".join([
    "attempt: 3",
    "tests: pass",
    "api_equiv_usd: 0.10",
    "thought: BENCH_DO_NOT_COPY",
    "total_cost_usd: 99",
])
all_prs = [
    {
        "number": 10,
        "body": body_10,
        "state": "MERGED",
        "headRefName": "feature/x",
        "updatedAt": "2026-10-26T12:00:00Z",
        "reviews": [
            {"state": "APPROVED", "submittedAt": "2026-10-26T13:00:00Z"},
        ],
    },
    {
        "number": 11,
        "body": body_11,
        "state": "OPEN",
        "headRefName": "factory/11-x",
        "updatedAt": "2026-10-26T15:00:00Z",
        "reviews": [
            {"state": "CHANGES_REQUESTED", "submittedAt": "2026-10-26T16:00:00Z"},
            {"state": "PENDING", "submittedAt": "2026-10-26T16:01:00Z"},
            {"state": "APPROVED", "submittedAt": "2026-10-19T00:00:00Z"},
        ],
    },
]
open_prs = [
    {"number": 11, "headRefName": "factory/11-x"},
    {"number": 12, "headRefName": "factory/12-old"},
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump(open_prs, handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 1.15 1/2 2 2 2
assert_same "$stdout_file" "$expected_file" stdout
if grep -F -q 'BENCH_DO_NOT_COPY' "$stdout_file" || grep -F -q '99' "$stdout_file"; then
  fail "stdout leaked a pull request field"
fi
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- case 2: cost only, empty reviews, nothing scored ----------------------

tname=case-2
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 2,
        "body": "api_equiv_usd: 2.00",
        "state": "OPEN",
        "headRefName": "feature/cost-only",
        "updatedAt": "2026-10-22T08:30:00Z",
        "reviews": [],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 2.00 n/a 0 0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- case 3: updated before the window. Open count is not taken from it. ---

tname=case-3
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
# The in-window review is on a dropped pull request, so it does not count.
# headRefName starts with factory/ but the open list is empty.
all_prs = [
    {
        "number": 3,
        "body": "api_equiv_usd: 5.00",
        "state": "OPEN",
        "headRefName": "factory/outside",
        "updatedAt": "2026-10-19T23:00:00Z",
        "reviews": [
            {"state": "APPROVED", "submittedAt": "2026-10-26T12:00:00Z"},
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- case 5: first gh read fails. Do not ask for open pull requests. -------

tname=case-5
prepare
GH_ALL_STATUS=1
export GH_ALL_STATUS
printf '%s\n' '[{"headRefName":"factory/should-not-be-read"}]' > "$open_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- case 6: first list is at the cap. Do not ask for open pull requests. --

tname=case-6
prepare
write_n_items "$all_json" 200
printf '%s\n' '[{"headRefName":"factory/should-not-be-read"}]' > "$open_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- second read fails or is capped: exit 7 and print nothing --------------

tname=open-fails
prepare
python3 - "$all_json" << 'PY'
import json
import sys

all_prs = [
    {
        "number": 4,
        "body": "api_equiv_usd: 1.00",
        "updatedAt": "2026-10-21T00:00:00Z",
        "reviews": [],
    },
]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
PY
GH_OPEN_STATUS=1
export GH_OPEN_STATUS
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"

tname=open-cap
prepare
python3 - "$all_json" << 'PY'
import json
import sys

all_prs = [
    {
        "number": 4,
        "body": "api_equiv_usd: 1.00",
        "updatedAt": "2026-10-21T00:00:00Z",
        "reviews": [],
    },
]
with open(sys.argv[1], "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
PY
write_n_items "$open_json" 200
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"

# --- unusable JSON ----------------------------------------------------------

tname=bad-json-all
prepare
printf '%s\n' 'not-json' > "$all_json"
printf '%s\n' '[{"headRefName":"factory/nope"}]' > "$open_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
assert_same "$log" "$expected_log" "gh log"

tname=bad-json-open
prepare
printf '%s\n' '[]' > "$all_json"
printf '%s\n' 'not-json' > "$open_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"

tname=json-object
prepare
printf '%s\n' '{"number":1}' > "$all_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
assert_same "$log" "$expected_log" "gh log"

# --- boundaries, cents, first match, review states, open prefix ------------

tname=edges
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
body_a = "\r\n".join([
    "total_cost_usd: 99",
    "api_equiv_usd: 1.234",
    "api_equiv_usd: 0.5",
    "api_equiv_usd: 8",
    "attempt: 2",
    "attempt: 1",
    "tests: pass",
]) + "\r\n"
all_prs = [
    {
        "number": 20,
        "body": body_a,
        "state": "MERGED",
        "headRefName": "feature/a",
        "updatedAt": "2026-10-20T00:00:00Z",
        "reviews": [
            {"state": "COMMENTED", "submittedAt": "2026-10-20T00:00:00Z"},
            {"state": "DISMISSED", "submittedAt": "2026-10-21T00:00:00Z"},
            {"state": "APPROVED", "submittedAt": "2026-10-27T00:00:00Z"},
            {"state": "APPROVED", "submittedAt": None},
            {"state": "APPROVED"},
            {"state": "APPROVED", "submittedAt": "nope"},
            {"state": "PENDING", "submittedAt": "2026-10-21T00:00:00Z"},
            {"state": "CHANGES_REQUESTED", "submittedAt": "2026-10-26T23:59:59.999Z"},
            {"state": "approved", "submittedAt": "2026-10-21T00:00:00Z"},
            {"state": "COMMENTED", "submittedAt": "2026-10-19T23:00:00Z"},
        ],
    },
    {
        "number": 21,
        "body": "api_equiv_usd: 9.00\nattempt: 1\ntests: pass\n",
        "updatedAt": "2026-10-27T00:00:00Z",
        "reviews": [
            {"state": "APPROVED", "submittedAt": "2026-10-26T12:00:00Z"},
        ],
    },
    {
        "number": 22,
        "body": "api_equiv_usd: 4.00",
        "updatedAt": "2026-10-19T23:59:59Z",
        "reviews": [],
    },
    {
        "number": 23,
        "body": "api_equiv_usd: 3.00",
        "updatedAt": None,
        "reviews": [],
    },
    {
        "number": 24,
        "body": "api_equiv_usd: 6",
        "updatedAt": "not-a-date",
        "reviews": [],
    },
    {
        "number": 25,
        "body": None,
        "updatedAt": "2026-10-26T12:00:00+00:00",
        "reviews": None,
    },
    {
        "number": 26,
        "body": "attempt: 1\ntests: pass\napi_equiv_usd: 1\n",
        "updatedAt": "2026-10-21T15:00:00.500Z",
        "reviews": [
            {"state": "APPROVED", "submittedAt": "2026-10-19T23:00:00-01:00"},
        ],
    },
    {
        "number": 27,
        "body": "api_equiv_usd: 7.00",
        "reviews": [],
    },
    {
        "number": 28,
        "body": "tests: pass\napi_equiv_usd: 0.01\n",
        "updatedAt": "2026-10-25T00:00:00Z",
        "reviews": [],
    },
    {
        "number": 29,
        "body": "",
        "updatedAt": "2026-10-25T01:00:00Z",
        "reviews": "nope",
    },
    {
        "number": 30,
        "body": "attempt: 1\ntests: pass \n",
        "updatedAt": "2026-10-25T02:00:00Z",
        "reviews": [],
    },
    {
        "number": 31,
        "body": "attempt: 10\nattempt: 4\nattempt: 1 \ntests: pass\napi_equiv_usd: 0.00\n",
        "updatedAt": "2026-10-25T03:00:00Z",
        "reviews": [],
    },
    None,
    42,
]
open_prs = [
    {"number": 1, "headRefName": "factory/a"},
    {"number": 2, "headRefName": "factory/"},
    {"number": 3, "headRefName": "factory"},
    {"number": 4, "headRefName": "Factory/x"},
    {"number": 5, "headRefName": "prefatory/factory/x"},
    {"number": 6, "headRefName": "notfactory/x"},
    {"number": 7, "headRefName": "factory-branch"},
    {"number": 8, "headRefName": ""},
    {"number": 9, "headRefName": None},
    {"number": 10},
    {"number": 11, "headRefName": 12},
    {"number": 12, "headRefName": "factory/nested/branch"},
    None,
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump(open_prs, handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
# 0.50 + 1.00 + 0.01 = 1.51. Scored: attempt 2, attempt 1 with pass, attempt 1
# whose tests line has a trailing space. One of those three is first-time-green.
# Fix attempts: (2-1) + (1-1) + (1-1) = 1. Review rounds: two on the first kept
# pull request plus the offset timestamp that lands on since midnight.
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 1.51 1/3 1 3 3
assert_same "$stdout_file" "$expected_file" stdout
if grep -F -q '99' "$stdout_file"; then
  fail "stdout leaked total_cost_usd"
fi
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# 199 items is under the cap and still produces a report.
tname=under-cap
prepare
write_n_items "$all_json" 199
printf '%s\n' '[]' > "$open_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"

# --- time to first human review --------------------------------------------
# Cohort is pull requests opened in the window. Start is createdAt. The first
# human event is the earliest review or issue comment by a non-bot user.
# These cases fail if the metric is missing or bots count as human.

# Human review, 3.0h. A later human comment must not replace it. A pull
# request opened before the window must stay out of the sample. Login "robot"
# is human: the [bot] check is a suffix, and is_bot false is not itself a mark.
tname=ttfr-human-review
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 1,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/human-review",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "robot", "is_bot": False},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T03:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "robot", "is_bot": False},
                "createdAt": "2026-10-21T05:00:00Z",
            },
        ],
    },
    {
        "number": 2,
        "body": "",
        "createdAt": "2026-10-19T00:00:00Z",
        "updatedAt": "2026-10-21T08:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-19T01:00:00Z",
            },
        ],
        "comments": [],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
# One in-window APPROVED review. The earlier pull request's review is before since.
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 1 0 3.0 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Human issue comment and no review, 2.5h. The earlier bot comment is not first.
tname=ttfr-human-comment
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 3,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/human-comment",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-22T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "coderabbitai[bot]", "is_bot": False},
                "createdAt": "2026-10-22T00:30:00Z",
            },
            {
                "author": {"login": "pat", "is_bot": False},
                "createdAt": "2026-10-22T02:30:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 0 0 2.5 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Only bot reviews and comments. Omitted from the median, counted on its own.
# Review rounds still count the bot reviews; that metric is unchanged.
tname=ttfr-only-bot
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 4,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/only-bot",
        "createdAt": "2026-10-23T00:00:00Z",
        "updatedAt": "2026-10-23T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "dependabot[bot]", "is_bot": False},
                "state": "APPROVED",
                "submittedAt": "2026-10-23T02:00:00Z",
            },
            {
                "author": {"login": "coderabbitai[bot]"},
                "state": "COMMENTED",
                "submittedAt": "2026-10-23T03:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "software-factory-line[bot]"},
                "createdAt": "2026-10-23T01:00:00Z",
            },
            {
                "author": {"login": "renovate", "is_bot": True},
                "createdAt": "2026-10-23T01:30:00Z",
            },
            {
                "author": {"login": "octoapp", "__typename": "Bot"},
                "createdAt": "2026-10-23T04:00:00Z",
            },
            {
                "author": {"login": "github-app", "type": "Bot"},
                "createdAt": "2026-10-23T05:00:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 2 0 n/a 0 1
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# A bot comment and a bot review are earlier than the human review. The hours
# are to the human review (8.0), not to coderabbitai[bot] at 0.5h or any later bot.
tname=ttfr-bot-not-first
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 5,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bot-then-human",
        "createdAt": "2026-10-24T00:00:00Z",
        "updatedAt": "2026-10-24T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "dependabot[bot]", "is_bot": False},
                "state": "APPROVED",
                "submittedAt": "2026-10-24T02:00:00Z",
            },
            {
                "author": {"login": "ada", "is_bot": False},
                "state": "COMMENTED",
                "submittedAt": "2026-10-24T08:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "software-factory-line[bot]"},
                "createdAt": "2026-10-24T00:30:00Z",
            },
            {
                "author": {"login": "coderabbitai[bot]", "is_bot": False},
                "createdAt": "2026-10-24T01:00:00Z",
            },
            {
                "author": {"login": "renovate", "is_bot": True},
                "createdAt": "2026-10-24T01:30:00Z",
            },
            {
                "author": {"login": "octoapp", "__typename": "Bot"},
                "createdAt": "2026-10-24T03:00:00Z",
            },
            {
                "author": {"login": "github-app", "type": "Bot"},
                "createdAt": "2026-10-24T04:00:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 2 0 8.0 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# 1h15m is 1.25 hours, which rounds half up to one decimal place: 1.3.
tname=ttfr-round-half-up
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 6,
        "body": "",
        "createdAt": "2026-10-21T00:00:00+00:00",
        "updatedAt": "2026-10-21T02:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T01:15:00Z",
            },
        ],
        "comments": [],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 1 0 1.3 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Median of 1.0, 2.0, 6.0 and 10.0 is 4.0. Omitted: bot-only, a human review
# timestamped before open, and a pull request whose review and comment fields
# are not lists. Opened before the window, and opened at --until, stay out.
# Opened at --since counts. Opened in the window with updatedAt after --until
# still counts here, and does not count as a review round.
tname=ttfr-median
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 10,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T01:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 11,
        "body": "",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-22T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "pat"},
                "createdAt": "2026-10-22T02:00:00Z",
            },
        ],
    },
    {
        "number": 12,
        "body": "",
        "createdAt": "2026-10-23T00:00:00Z",
        "updatedAt": "2026-10-23T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "dependabot[bot]"},
                "state": "APPROVED",
                "submittedAt": "2026-10-23T01:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "coderabbitai[bot]"},
                "createdAt": "2026-10-23T00:30:00Z",
            },
        ],
    },
    {
        "number": 13,
        "body": "",
        "createdAt": "2026-10-19T00:00:00Z",
        "updatedAt": "2026-10-21T08:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-19T01:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 14,
        "body": "",
        "createdAt": "2026-10-27T00:00:00Z",
        "updatedAt": "2026-10-26T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-19T02:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 15,
        "body": "",
        "createdAt": "2026-10-20T00:00:00Z",
        "updatedAt": "2026-10-20T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-20T06:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 16,
        "body": "",
        "createdAt": "2026-10-26T00:00:00Z",
        "updatedAt": "2026-10-28T00:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-26T10:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 17,
        "body": "",
        "createdAt": "2026-10-25T10:00:00Z",
        "updatedAt": "2026-10-25T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-25T09:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 18,
        "body": "",
        "createdAt": "2026-10-25T00:00:00Z",
        "updatedAt": "2026-10-25T01:00:00Z",
        "reviews": "nope",
        "comments": None,
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
# Review rounds: #10, #12, #15, and #17 (updated in the window, submitted in
# the window). #16 is updated after --until, so its review is not a round.
# Nearest-rank p75 of 1.0, 2.0, 6.0 and 10.0 is 6.0 (rank 3 of 4). None
# are over 24h, so that count stays 0.
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 4 0 4.0 4 3 6.0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# `gh pr list` comment authors are only {"login": "coderabbitai"}: no is_bot
# and no [bot] suffix. A comment seconds after open must not count. The later
# human review is the first event. A pull request whose only event is that
# comment is omitted. CodeRabbitAI (different case, still no is_bot) is the
# same bot. Median of 4.0h and 8.0h is 6.0h. This fails if the bare login is
# human: the median collapses toward 0.0h.
tname=ttfr-bare-coderabbitai
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 21,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-coderabbitai",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada", "is_bot": False},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T04:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "coderabbitai"},
                "createdAt": "2026-10-21T00:00:05Z",
            },
        ],
    },
    {
        "number": 22,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-coderabbitai-only",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-22T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "coderabbitai"},
                "createdAt": "2026-10-22T00:00:03Z",
            },
        ],
    },
    {
        "number": 23,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-coderabbitai-case",
        "createdAt": "2026-10-23T00:00:00Z",
        "updatedAt": "2026-10-23T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada", "is_bot": False},
                "state": "APPROVED",
                "submittedAt": "2026-10-23T08:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "CodeRabbitAI"},
                "createdAt": "2026-10-23T00:00:05Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
# Two in-window human reviews (4.0h and 8.0h). The median is their mean,
# 6.0h. Nearest-rank p75 of two values is the slower one, 8.0h. The
# bot-only pull request adds none. Neither human wait is over 24h.
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 2 0 6.0 2 1 8.0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Bare dependabot, no is_bot and no [bot] suffix. Comment at +4s must not
# count. The later human comment is first (2.5h, not 0.0h).
tname=ttfr-bare-dependabot
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 24,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-dependabot",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-22T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "dependabot"},
                "createdAt": "2026-10-22T00:00:04Z",
            },
            {
                "author": {"login": "pat", "is_bot": False},
                "createdAt": "2026-10-22T02:30:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 0 0 2.5 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Bare github-actions, no is_bot and no [bot] suffix. Comment at +6s must not
# count. The later human review is first (6.0h, not 0.0h).
tname=ttfr-bare-github-actions
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 25,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-github-actions",
        "createdAt": "2026-10-23T00:00:00Z",
        "updatedAt": "2026-10-23T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada", "is_bot": False},
                "state": "APPROVED",
                "submittedAt": "2026-10-23T06:00:00Z",
            },
        ],
        "comments": [
            {
                "author": {"login": "github-actions"},
                "createdAt": "2026-10-23T00:00:06Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 1 0 6.0 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Bare software-factory-line, no is_bot and no [bot] suffix. Comment at +8s
# must not count. The later human comment is first (3.0h, not 0.0h).
tname=ttfr-bare-software-factory-line
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 26,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-software-factory-line",
        "createdAt": "2026-10-24T00:00:00Z",
        "updatedAt": "2026-10-24T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "software-factory-line"},
                "createdAt": "2026-10-24T00:00:08Z",
            },
            {
                "author": {"login": "pat", "is_bot": False},
                "createdAt": "2026-10-24T03:00:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 0 0 3.0 1 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# gh pr list author is only {"login": "weekly-digest"}: not a known-bot name,
# no [bot] suffix, no is_bot. The issue-comment read is the bot signal:
# user.type Bot, REST login weekly-digest[bot]. A comment at +5s must not
# count. The later human comment is first (4.0h). A pull request whose only
# event is that App is omitted. ada is type User on the same read and still
# counts. One paginated call covers every comment. This fails if the bare
# login is human: the median collapses to 0.0h and the App-only pull request
# is not omitted.
tname=ttfr-bare-app-user-type
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 30,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-app",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "weekly-digest"},
                "createdAt": "2026-10-21T00:00:05Z",
            },
            {
                "author": {"login": "ada"},
                "createdAt": "2026-10-21T04:00:00Z",
            },
        ],
    },
    {
        "number": 31,
        "body": "",
        "state": "OPEN",
        "headRefName": "feature/bare-app-only",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-22T12:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "weekly-digest"},
                "createdAt": "2026-10-22T00:00:03Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
cat > "$actor_json" << 'EOF'
[
  {
    "id": 9001,
    "created_at": "2026-10-21T00:00:05Z",
    "issue_url": "https://api.github.com/repos/acme/software-factory/issues/30",
    "user": {"login": "weekly-digest[bot]", "type": "Bot"}
  },
  {
    "id": 9002,
    "created_at": "2026-10-22T00:00:03Z",
    "issue_url": "https://api.github.com/repos/acme/software-factory/issues/31",
    "user": {"login": "weekly-digest[bot]", "type": "Bot"}
  },
  {
    "id": 9003,
    "created_at": "2026-10-21T04:00:00Z",
    "issue_url": "https://api.github.com/repos/acme/software-factory/issues/30",
    "user": {"login": "ada", "type": "User"}
  }
]
EOF
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 0 0 4.0 1 1
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
write_actor_call "$expected_log" "$default_repo" "$default_since"
assert_same "$actor_log" "$expected_log" "gh actor log"
assert_no_mutations

# The issue-comment read failed. Exit 7, no stdout. The pr list log is unchanged.
tname=ttfr-actor-lookup-fails
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 40,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T01:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "weekly-digest"},
                "createdAt": "2026-10-21T00:10:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
GH_ACTOR_STATUS=1
export GH_ACTOR_STATUS
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
write_actor_call "$expected_log" "$default_repo" "$default_since"
assert_same "$actor_log" "$expected_log" "gh actor log"
assert_no_mutations

# A 200 response that is not a JSON list is a failed read. Exit 7, no stdout.
tname=ttfr-actor-lookup-not-list
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 41,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T01:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "weekly-digest"},
                "createdAt": "2026-10-21T00:10:00Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
printf '%s\n' '{"message":"nope"}' > "$actor_json"
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 7
assert_empty "$stdout_file" stdout
assert_empty "$stderr_file" stderr
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
write_actor_call "$expected_log" "$default_repo" "$default_since"
assert_same "$actor_log" "$expected_log" "gh actor log"
assert_no_mutations

# One pull request: nearest-rank p75 is that only value, the same as the median.
# This fails if a small sample prints n/a, or if rank is off by one.
tname=ttfr-p75-one
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 50,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T05:00:00Z",
            },
        ],
        "comments": [],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 1 0 5.0 1 0 5.0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Two pull requests, 1.0h and 10.0h. The median is their mean, 5.5h.
# Nearest-rank p75 is the slower of the two, 10.0h, not the mean and not
# a point interpolated between them. Neither is over 24h.
tname=ttfr-p75-two
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 51,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T01:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 52,
        "body": "",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-22T12:00:00Z",
        "reviews": [
            {
                "author": {"login": "pat"},
                "state": "APPROVED",
                "submittedAt": "2026-10-22T10:00:00Z",
            },
        ],
        "comments": [],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 2 0 5.5 2 0 10.0 0
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# Sample of 1.0h, exactly 24h, 24h+1s, and 48h. Exactly 24h is not over.
# 24h+1s and 48h are, so the count is 2. The bot-only pull request is
# omitted and is not in that count. Median of the four is 24.0h (the mean
# of exactly 24h and 24h+1s, which still prints 24.0). Nearest-rank p75 is
# rank 3, the 24h+1s value, which also prints 24.0.
tname=ttfr-over-24h
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 53,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T01:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T01:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 54,
        "body": "",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-23T00:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-23T00:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 55,
        "body": "",
        "createdAt": "2026-10-23T00:00:00Z",
        "updatedAt": "2026-10-24T00:00:01Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-24T00:00:01Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 56,
        "body": "",
        "createdAt": "2026-10-24T00:00:00Z",
        "updatedAt": "2026-10-26T00:00:00Z",
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-26T00:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 57,
        "body": "",
        "createdAt": "2026-10-25T00:00:00Z",
        "updatedAt": "2026-10-25T01:00:00Z",
        "reviews": [],
        "comments": [
            {
                "author": {"login": "coderabbitai"},
                "createdAt": "2026-10-25T00:00:01Z",
            },
        ],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
write_report "$expected_file" "$default_repo" "$default_since" "$default_until" 0.00 n/a 0 4 0 24.0 4 1 24.0 2
assert_same "$stdout_file" "$expected_file" stdout
write_all_call "$expected_log" "$default_repo" "$default_since"
append_open_call "$expected_log" "$default_repo"
assert_same "$log" "$expected_log" "gh log"
assert_no_mutations

# --- agent/human authors and wait vs review --------------------------------
# Agent PR (App author): bot review at +0.5h is ignored, human comment at +2h
# is pickup (wait 2.0h), human approval at +5h ends the review (3.0h in
# review). Human PR: approval at +30h is both pickup and decision (wait 30.0h,
# over 24h, 0.0h in review). Dependabot PR: comment at +1h, no decision. Human
# PR with no human event is omitted.
# Existing tests: added fixture data and new cases only, no assertion changed.
tname=ttfr-author-split
prepare
python3 - "$all_json" "$open_json" << 'PY'
import json
import sys

all_path, open_path = sys.argv[1], sys.argv[2]
all_prs = [
    {
        "number": 40,
        "body": "",
        "createdAt": "2026-10-21T00:00:00Z",
        "updatedAt": "2026-10-21T12:00:00Z",
        "author": {"login": "app/software-factory-line", "is_bot": True},
        "reviews": [
            {
                "author": {"login": "coderabbitai[bot]"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T00:30:00Z",
            },
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-21T05:00:00Z",
            },
        ],
        "comments": [
            {"author": {"login": "pat"}, "createdAt": "2026-10-21T02:00:00Z"},
        ],
    },
    {
        "number": 41,
        "body": "",
        "createdAt": "2026-10-22T00:00:00Z",
        "updatedAt": "2026-10-23T12:00:00Z",
        "author": {"login": "pat"},
        "reviews": [
            {
                "author": {"login": "ada"},
                "state": "APPROVED",
                "submittedAt": "2026-10-23T06:00:00Z",
            },
        ],
        "comments": [],
    },
    {
        "number": 42,
        "body": "",
        "createdAt": "2026-10-24T00:00:00Z",
        "updatedAt": "2026-10-24T12:00:00Z",
        "author": {"login": "dependabot[bot]"},
        "reviews": [],
        "comments": [
            {"author": {"login": "ada"}, "createdAt": "2026-10-24T01:00:00Z"},
        ],
    },
    {
        "number": 43,
        "body": "",
        "createdAt": "2026-10-25T00:00:00Z",
        "updatedAt": "2026-10-25T12:00:00Z",
        "author": {"login": "pat"},
        "reviews": [],
        "comments": [],
    },
]
with open(all_path, "w", encoding="utf-8") as handle:
    json.dump(all_prs, handle)
    handle.write("\n")
with open(open_path, "w", encoding="utf-8") as handle:
    json.dump([], handle)
    handle.write("\n")
PY
run_script --repo "$default_repo" --since "$default_since" --until "$default_until"
assert_status 0
assert_empty "$stderr_file" stderr
cat > "$expected_file" << 'EOF'
| time to first human review agent hours | 1.5 |
| time to first human review agent p75 hours | 2.0 |
| time to first human review agent over 24h | 0 |
| time to first human review agent sample | 2 |
| time to first human review agent omitted | 0 |
| time to first human review human hours | 30.0 |
| time to first human review human p75 hours | 30.0 |
| time to first human review human over 24h | 1 |
| time to first human review human sample | 1 |
| time to first human review human omitted | 1 |
| wait before human pickup hours | 2.0 |
| wait before human pickup p75 hours | 30.0 |
| wait before human pickup over 24h | 1 |
| time in human review hours | 1.5 |
| time in human review p75 hours | 3.0 |
| time in human review sample | 2 |
EOF
assert_same "$split_rows_file" "$expected_file" "split rows"
assert_no_mutations

# The reporter prints non-empty captured output and does not die on its own
# printf. Drive fail() directly in a subshell with known captured content.
tname=reporter-survives-output
reporter_out=$root/reporter.out
reporter_err=$root/reporter.err
printf '%s\n' 'captured-stdout-line' > "$root/rep-stdout.txt"
printf '%s\n' 'captured-stderr-line' > "$root/rep-stderr.txt"
printf '%s\n' 'captured-log-line' > "$root/rep-log.txt"
set +e
(
  stdout_file=$root/rep-stdout.txt
  stderr_file=$root/rep-stderr.txt
  log=$root/rep-log.txt
  fail "deliberate reporter check"
) > "$reporter_out" 2> "$reporter_err"
reporter_status=$?
set -e
[[ "$reporter_status" -eq 1 ]] || fail "reporter exited $reporter_status, expected 1"
for line in captured-stdout-line captured-stderr-line captured-log-line '--- stdout ---' '--- stderr ---' '--- gh log ---'; do
  grep -F -q -- "$line" "$reporter_err" || fail "reporter output is missing [$line]"
done
if grep -E -q 'invalid option|usage: printf' "$reporter_err"; then
  fail "reporter printed a printf usage error"
fi

printf '%s\n' "ok  factory-pr-metrics tests"
