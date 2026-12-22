#!/usr/bin/env bash
# Behaviour tests for adapters/*/run.sh. ShellCheck covers this file.
# Fake provider CLIs on PATH record their argv under $MOCK; no CLI is invoked
# for real and nothing contacts GitHub.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root_dir=$(cd "$here/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
MOCK=$work/mock
BIN=$work/bin
mkdir -p "$MOCK" "$BIN"

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
pass() { echo "ok: $tname"; }
assert_contains() {
  [[ "$1" == *"$2"* ]] || fail "expected to contain [$2], got [$1]"
}
assert_not_contains() {
  [[ "$1" != *"$2"* ]] || fail "expected NOT to contain [$2], got [$1]"
}

prompt=$work/PROMPT.md
printf 'station prompt body\n' > "$prompt"

# The adapters start a model CLI only inside the station container (#424).
# scripts/station-run.sh sets this marker there; the cases below stand in for
# it, and the last section checks the refusal without it.
export FACTORY_STATION_CONTAINER=1

# A fake CLI that advertises the flags named in FAKE_HELP and logs its argv.
make_fake() {
  local name=$1 help=$2
  cat > "$BIN/$name" << FAKE
#!/usr/bin/env bash
set -euo pipefail
if [[ "\$*" == *--help* ]]; then
  printf '%s\n' "$help"
  if [[ "\${FAKE_LARGE_HELP:-0}" == 1 ]]; then
    head -c 1048576 /dev/zero
  fi
  exit 0
fi
printf '%s\0' "\$@" >> "$MOCK/$name.argv"
previous=""
for arg in "\$@"; do
  if [[ "\$previous" == --file ]]; then
    cat -- "\$arg" > "$MOCK/$name.prompt"
  fi
  previous="\$arg"
done
if [[ "$name" == claude ]]; then
  cat > "$MOCK/claude.stdin"
fi
exit 0
FAKE
  chmod +x "$BIN/$name"
}

argv_of() { tr '\0' ' ' < "$MOCK/$1.argv"; }

run_adapter() {
  local provider=$1; shift
  PATH="$BIN:$PATH" bash "$root_dir/adapters/$provider/run.sh" "$@" 2>&1
}

# --- contract: every adapter rejects a missing prompt -----------------------
for provider in opencode grok claudecode; do
  tname="$provider rejects a missing prompt"
  make_fake "$provider" "--prompt-file --print --dir"
  out=$(run_adapter "$provider" --role reviewer || true)
  assert_contains "$out" "missing"
  pass
done

# --- opencode: no --dir when the CLI does not advertise it ------------------
tname="opencode omits --dir on a CLI without it"
rm -f "$MOCK/opencode.argv"
make_fake opencode "--auto --title --file --model"
run_adapter opencode --role reviewer --prompt "$prompt" --issue 138 >/dev/null
[[ -f "$MOCK/opencode.argv" ]] || fail "opencode was never invoked"
got=$(argv_of opencode)
assert_not_contains "$got" "--dir"
assert_contains "$got" "run"
assert_contains "$got" "--file"
assert_contains "$got" "factory:reviewer#138"
pass

# --- opencode: uses --dir when the CLI does advertise it --------------------
tname="opencode passes --dir on a CLI that supports it"
rm -f "$MOCK/opencode.argv"
make_fake opencode "--auto --dir --title --file"
run_adapter opencode --role reviewer --prompt "$prompt" >/dev/null
assert_contains "$(argv_of opencode)" "--dir"
pass

# --- grok: a missing CLI and an unsupported CLI differ ----------------------
tname="grok reports a missing CLI distinctly"
out=$(PATH="$work/empty:/usr/bin:/bin" bash "$root_dir/adapters/grok/run.sh" \
  --role reviewer --prompt "$prompt" 2>&1 || true)
assert_contains "$out" "not found in PATH"
pass

tname="grok reports an unsupported CLI distinctly"
make_fake grok "--help --version"
out=$(run_adapter grok --role reviewer --prompt "$prompt" || true)
assert_contains "$out" "does not support --prompt-file"
assert_not_contains "$out" "not found in PATH"
pass

# --- claudecode: implemented, builder included ------------------------------
# This replaces an assertion that claudecode REFUSED builder. The refusal was
# based on a false premise -- that builder requires scripts/run-work-order.sh,
# which is the grok path only -- so the behaviour it pinned was wrong (#158).
tname="claudecode runs the builder role"
rm -f "$MOCK/claude.argv"
make_fake claude "--print --append-system-prompt --permission-mode"
run_adapter claudecode --role builder --prompt "$prompt" --issue 154 >/dev/null
[[ -f "$MOCK/claude.argv" ]] || fail "claude was never invoked for builder"
got=$(argv_of claude)
assert_contains "$got" "--print"
assert_contains "$got" "--permission-mode"
assert_contains "$got" "--append-system-prompt"
pass

tname="claudecode does not refuse the builder role"
make_fake claude "--print --append-system-prompt --permission-mode"
out=$(run_adapter claudecode --role builder --prompt "$prompt" 2>&1 || true)
assert_not_contains "$out" "builder is not supported on claudecode"
assert_not_contains "$out" "run-work-order.sh calls the grok CLI directly"
pass

tname="claudecode runs a non-builder role in print mode"
rm -f "$MOCK/claude.argv"
make_fake claude "--print --append-system-prompt --permission-mode"
run_adapter claudecode --role reviewer --prompt "$prompt" --issue 138 >/dev/null
[[ -f "$MOCK/claude.argv" ]] || fail "claude was never invoked"
got=$(argv_of claude)
assert_contains "$got" "--print"
assert_contains "$got" "--permission-mode"
# AGENTS.md is handed over as the system prompt: that is this CLI's equivalent
# of grok's --rules, so a station without it would run without the rules.
assert_contains "$got" "--append-system-prompt"
assert_contains "$got" "AGENTS.md: shared rules for the software factory"
assert_contains "$(cat "$MOCK/claude.stdin")" "station prompt body"
pass

tname="claudecode reports a missing CLI distinctly"
mkdir -p "$work/empty"
out=$(PATH="$work/empty:/usr/bin:/bin" bash "$root_dir/adapters/claudecode/run.sh" \
  --role reviewer --prompt "$prompt" 2>&1 || true)
assert_contains "$out" "not found in PATH"
pass

# Relative prompts must still identify the caller's file after changing directories.
mkdir -p "$work/caller dir/nested dir"
cp "$prompt" "$work/caller dir/nested dir/PROMPT.md"
for mode in opencode-cd opencode-dir claudecode; do
  tname="$mode reads a relative prompt from another directory"
  provider=opencode
  case "$mode" in
    opencode-cd) make_fake opencode "--auto --title --file" ;;
    opencode-dir) make_fake opencode "--auto --dir --title --file" ;;
    claudecode)
      provider=claudecode
      make_fake claude "--print --append-system-prompt --permission-mode"
      ;;
  esac
  (cd "$work/caller dir" && run_adapter "$provider" --role reviewer --prompt "nested dir/PROMPT.md") >/dev/null
  if [[ "$provider" == opencode ]]; then
    assert_contains "$(argv_of opencode)" "--file $work/caller dir/nested dir/PROMPT.md"
    cmp "$prompt" "$MOCK/opencode.prompt" || fail "wrong attached prompt"
  else
    assert_contains "$(cat "$MOCK/claude.stdin")" "station prompt body"
  fi
  pass
done

# Help larger than a pipe buffer must be drained even when a flag matches early.
for provider in opencode grok claudecode; do
  tname="$provider handles large help output"
  make_fake opencode "--auto --dir --title --file"
  make_fake grok "--prompt-file"
  make_fake claude "--print --append-system-prompt --permission-mode"
  rm -f "$MOCK/opencode.argv"
  FAKE_LARGE_HELP=1 run_adapter "$provider" --role reviewer --prompt "$prompt" >/dev/null
  if [[ "$provider" == opencode ]]; then
    assert_contains "$(argv_of opencode)" "--dir"
  fi
  pass
done

# --- FACTORY_MODEL: the station's model is a factory decision --------------
tname="claudecode defaults to sonnet"
rm -f "$MOCK/claude.argv"
make_fake claude "--print --append-system-prompt --permission-mode --model"
( unset FACTORY_MODEL; run_adapter claudecode --role reviewer --prompt "$prompt" ) >/dev/null
assert_contains "$(argv_of claude)" "--model sonnet"
pass

tname="FACTORY_MODEL overrides the claudecode default"
rm -f "$MOCK/claude.argv"
make_fake claude "--print --append-system-prompt --permission-mode --model"
FACTORY_MODEL=opus run_adapter claudecode --role reviewer --prompt "$prompt" >/dev/null
got=$(argv_of claude)
assert_contains "$got" "--model opus"
assert_not_contains "$got" "--model sonnet"
pass

tname="claudecode still runs on a CLI with no --model"
rm -f "$MOCK/claude.argv"
make_fake claude "--print --append-system-prompt --permission-mode"
run_adapter claudecode --role reviewer --prompt "$prompt" >/dev/null
got=$(argv_of claude)
assert_not_contains "$got" "--model"
assert_contains "$got" "--print"
pass

tname="opencode defaults no model"
rm -f "$MOCK/opencode.argv"
make_fake opencode "--auto --title --file --model"
( unset FACTORY_MODEL; run_adapter opencode --role reviewer --prompt "$prompt" ) >/dev/null
assert_not_contains "$(argv_of opencode)" "--model"
pass

tname="FACTORY_MODEL reaches opencode when set"
rm -f "$MOCK/opencode.argv"
make_fake opencode "--auto --title --file --model"
FACTORY_MODEL="anthropic/claude-sonnet-5" run_adapter opencode --role reviewer --prompt "$prompt" >/dev/null
assert_contains "$(argv_of opencode)" "--model anthropic/claude-sonnet-5"
pass

# --- outside the station container an adapter starts no model CLI (#424) -----
for provider in opencode grok claudecode; do
  cli=$provider
  [[ $provider != claudecode ]] || cli=claude
  tname="$provider refuses to start its CLI outside the station container"
  make_fake "$cli" "--prompt-file --print --dir --auto --title --file --permission-mode --model"
  rm -f "$MOCK/$cli.argv"
  code=0
  out=$(env -u FACTORY_STATION_CONTAINER PATH="$BIN:$PATH" \
    bash "$root_dir/adapters/$provider/run.sh" --role reviewer --prompt "$prompt" 2>&1) || code=$?
  [[ $code -eq 9 ]] || fail "exited $code, want 9: $out"
  assert_contains "$out" "outside the station container"
  [[ ! -e "$MOCK/$cli.argv" ]] || fail "the $cli CLI was started on the host"
  pass
done

tname="the grok builder is not refused: run-work-order.sh starts its own container"
grep -n -q 'FACTORY_STATION_CONTAINER' "$root_dir/adapters/grok/run.sh" || fail "the grok adapter has no container check"
# shellcheck disable=SC2016  # the adapter's literal text
builder_line=$(grep -n 'run-work-order.sh" "\$work_order"' "$root_dir/adapters/grok/run.sh" | head -n 1 | cut -d: -f1)
guard_line=$(grep -n 'FACTORY_STATION_CONTAINER' "$root_dir/adapters/grok/run.sh" | head -n 1 | cut -d: -f1)
[[ -n "$builder_line" && "$builder_line" -lt "$guard_line" ]] || fail "the container check comes before the builder hand-over"
pass

# --- container-env: opencode settings go in by name (#596) --------------------
ce_cmd() { # provider, forward list, then the environment: prints the runtime argv, one word per line
  (
    die() { echo "die $*" >&2; return "$1"; }
    export FACTORY_CONTAINER_RUNTIME=true FACTORY_CONTAINER_IMAGE=img FACTORY_CONTAINER_NETWORK=none
    unset OPENCODE_API_KEY OPENROUTER_API_KEY OPENAI_API_KEY ANTHROPIC_API_KEY OPENCODE_CONFIG_CONTENT FACTORY_MODEL
    local provider=$1 forward=$2
    shift 2
    local kv; for kv in "$@"; do export "${kv?}"; done
    # shellcheck source=scripts/container-env.sh
    source "$root_dir/scripts/container-env.sh"
    station_container_command "$provider" "$work" "$forward" || exit 9
    printf '%s\n' "${station_cmd[@]}"
  )
}

tname="container-env forwards OPENCODE_CONFIG_CONTENT and FACTORY_MODEL to opencode by name"
cfg='{"provider":{"ollama":{"options":{"baseURL":"http://lan:11434/v1"}}}}'
out=$(ce_cmd opencode FACTORY_MODEL OPENCODE_API_KEY=k "OPENCODE_CONFIG_CONTENT=$cfg" FACTORY_MODEL=ollama/m)
assert_contains "$out" $'--env\nOPENCODE_CONFIG_CONTENT'
assert_contains "$out" $'--env\nFACTORY_MODEL'
assert_not_contains "$out" "baseURL"
assert_not_contains "$out" "ollama/m"
[[ $(grep -c '^FACTORY_MODEL$' <<< "$out") -eq 1 ]] || fail "FACTORY_MODEL forwarded more than once"
pass

tname="container-env forwards FACTORY_MODEL to opencode even when the caller did not ask"
out=$(ce_cmd opencode "" OPENCODE_API_KEY=k FACTORY_MODEL=ollama/m)
assert_contains "$out" $'--env\nFACTORY_MODEL'
pass

tname="a local opencode provider needs no API key"
out=$(ce_cmd opencode FACTORY_MODEL "OPENCODE_CONFIG_CONTENT=$cfg") || fail "refused to start without a key"
assert_contains "$out" $'--env\nOPENCODE_CONFIG_CONTENT'
pass

tname="container-env keeps OPENCODE_CONFIG_CONTENT from other providers and still needs a key without it"
out=$(ce_cmd claudecode FACTORY_MODEL CLAUDE_CODE_OAUTH_TOKEN=t "OPENCODE_CONFIG_CONTENT=$cfg")
assert_not_contains "$out" "OPENCODE_CONFIG_CONTENT"
code=0
ce_cmd opencode FACTORY_MODEL FACTORY_MODEL=ollama/m > /dev/null 2>&1 || code=$?
[[ $code -eq 9 ]] || fail "opencode with no key and no config should exit 9, got $code"
pass

# --- grok: flags locked, refused tool call fails (#504) ----------------------
tname="grok non-builder role passes --prompt-file, --rules and --always-approve"
rm -f "$MOCK/grok.argv"
make_fake grok "--prompt-file"
run_adapter grok --role foreman --prompt "$prompt" > /dev/null
argv=$(argv_of grok)
assert_contains "$argv" "--prompt-file $prompt "
assert_contains "$argv" "--rules "
assert_contains "$argv" "--always-approve"
pass

tname="grok --always-approve is not passed outside the station container"
rm -f "$MOCK/grok.argv"
code=0
out=$(env -u FACTORY_STATION_CONTAINER PATH="$BIN:$PATH" bash "$root_dir/adapters/grok/run.sh" --role foreman --prompt "$prompt" 2>&1) || code=$?
[[ $code -eq 9 ]] || fail "expected exit 9 outside the container, got $code"
[[ ! -e "$MOCK/grok.argv" ]] || fail "grok was started outside the container"
pass

tname="grok refused tool call exits non-zero even when grok exits 0"
make_fake grok "--prompt-file"
sed -i 's|^exit 0$|echo "permission required: Execute gh was not run, as a headless run cannot ask for approval"; exit 0|' "$BIN/grok"
code=0
out=$(run_adapter grok --role foreman --prompt "$prompt") || code=$?
[[ $code -ne 0 ]] || fail "refused tool call exited 0"
assert_contains "$out" "grok-adapter:"
assert_contains "$out" "cannot ask for approval"
pass

tname="grok output that only quotes the refusal phrase is not a refusal"
make_fake grok "--prompt-file"
# shellcheck disable=SC2016  # backticks are literal text for the fake grok script
sed -i 's|^exit 0$|echo "permission required is a phrase; the text `was not run, as a headless run cannot ask for approval` is quoted here"; exit 0|' "$BIN/grok"
code=0
out=$(run_adapter grok --role foreman --prompt "$prompt") || code=$?
[[ $code -eq 0 ]] || fail "quoted phrase treated as refusal, exit $code"
pass

tname="grok keeps its own non-zero exit code"
make_fake grok "--prompt-file"
sed -i 's|^exit 0$|exit 7|' "$BIN/grok"
code=0
out=$(run_adapter grok --role foreman --prompt "$prompt") || code=$?
[[ $code -eq 7 ]] || fail "expected exit 7, got $code"
pass

echo "all adapter tests passed"
