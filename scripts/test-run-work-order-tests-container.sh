#!/usr/bin/env bash
# Offline tests (#164): scripts/run-work-order.sh runs the work order's
# test_command inside the station image, never on the host, and passes no
# model credential or GitHub token in. A fake runtime records its argv.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
HOME=$(mktemp -d)
export HOME
unset GH_TOKEN GITHUB_TOKEN XAI_API_KEY CLAUDE_CODE_OAUTH_TOKEN FACTORY_CONTAINER_IMAGE \
  FACTORY_CONTAINER_RUNTIME FACTORY_CONTAINER_PROXY
# shellcheck source=scripts/run-work-order.sh
source "$here/run-work-order.sh"

ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT" "$HOME"' EXIT
tname=startup
ORIG_PATH=$PATH
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "$3"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "$3"; }

tname="main-does-not-run-tests-on-the-host"
src=$(declare -f main)
# shellcheck disable=SC2016 # matching source text
assert_contains "$src" '"${tests_cmd[@]}" bash -c "$tests"' "main does not run the tests through tests_cmd"
# shellcheck disable=SC2016
[[ "$(printf '%s\n' "$src" | grep -c 'bash -c "\$tests"')" == 1 ]] \
  || fail "main runs bash -c \"\$tests\" more than once (a host run is left)"
# shellcheck disable=SC2016
if printf '%s\n' "$src" | grep -E '^[[:space:]]*(env -i .*)?bash -c "\$tests"' > /dev/null; then
  fail "main runs the tests directly on the host"
fi

mkdir -p "$ROOT/bin"
cat > "$ROOT/bin/podman" << 'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == network && "${2:-}" == inspect ]]; then
  printf '%s\n' '[{"name": "factory-egress-test", "internal": true}]'
  exit 0
fi
printf '%s\n' "$@" > "$FAKE_ARGV"
exit 0
MOCK
chmod +x "$ROOT/bin/podman"
export FAKE_ARGV=$ROOT/argv.txt
export PATH="$ROOT/bin:$PATH"
export FACTORY_CONTAINER_NETWORK=factory-egress-test FACTORY_CONTAINER_IMAGE=factory-station:test
export XAI_API_KEY=sentinel-164-xai GH_TOKEN=sentinel-164-gh GITHUB_TOKEN=sentinel-164-ghub
export CLAUDE_CODE_OAUTH_TOKEN=sentinel-164-claude

tname="tests-run-in-the-station-image"
clone=$ROOT/clone
mkdir -p "$clone"
setup_env=("PATH=/host/venv/bin:/usr/bin" "VIRTUAL_ENV=$clone.venv" "GH_TOKEN=sentinel-164-gh" "XAI_API_KEY=sentinel-164-xai")
build_tests_command "$clone"
"${tests_cmd[@]}" bash -c 'true'
argv=$(tr '\n' ' ' < "$FAKE_ARGV")
assert_contains "$argv" "run --rm" "the tests did not go through the runtime"
assert_contains "$argv" "$clone:$clone" "the clone is not mounted"
assert_contains "$argv" "--workdir $clone" "the clone is not the working directory"
assert_contains "$argv" "--tmpfs /factory-tmp:exec" "TMPDIR is noexec, so suites cannot run the stubs they write there"
assert_contains "$argv" "--tmpfs /factory-home:exec" "HOME is noexec, so suites cannot run the stubs they write there"
assert_contains "$argv" "factory-station:test bash -c true" "the tests do not run in the station image"
assert_contains "$argv" "VIRTUAL_ENV=$clone.venv" "the setup snapshot's variables are not forwarded"
assert_not_contains "$argv" "PATH=/host" "the host PATH was forwarded"
assert_not_contains "$argv" "$clone.venv:" "a venv was mounted though setup made none"

tname="python-venv-is-mounted-and-first-on-path"
mkdir -p "$clone.venv/bin"
build_tests_command "$clone"
"${tests_cmd[@]}" bash -c 'true'
vargv=$(tr '\n' ' ' < "$FAKE_ARGV")
assert_contains "$vargv" "$clone.venv:$clone.venv" "the setup venv beside the clone is not mounted"
assert_contains "$vargv" "PATH=$clone.venv/bin:/usr/local/sbin" "the venv's bin is not first on the tests container's PATH"
assert_not_contains "$vargv" "PATH=/host" "the host PATH was forwarded"
rmdir "$clone.venv/bin" "$clone.venv"

tname="no-credentials-in-the-tests-container"
for secret in sentinel-164-xai sentinel-164-gh sentinel-164-ghub sentinel-164-claude; do
  assert_not_contains "$argv" "$secret" "a secret value is on the runtime argv"
done
for name in XAI_API_KEY GH_TOKEN GITHUB_TOKEN CLAUDE_CODE_OAUTH_TOKEN; do
  assert_not_contains "$argv" "$name" "$name is passed to the tests container"
done

tname="no-runtime-stops-before-tests"
export PATH="$ROOT/empty"
code=0
(build_tests_command "$clone") 2> /dev/null || code=$?
PATH=$ORIG_PATH
[[ $code -eq 9 ]] || fail "expected exit 9 with no runtime, got $code"

echo "ok  run-work-order tests run in the station image"
