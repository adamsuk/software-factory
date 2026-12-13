#!/usr/bin/env bash
# Behaviour tests for the fresh-container grok child in
# scripts/run-work-order.sh (sandbox-no-secrets, #221). CI lints this file
# with shellcheck. It prints only pass/fail and never a sentinel value.
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
# Private HOME before any factory script runs, so this suite never touches the
# box's real gh config, App key or secrets directory. Drop ambient secret
# names and the container settings, without printing their values.
HOME=$(mktemp -d)
export HOME
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN \
  FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE \
  FACTORY_GH_APP_ENV_FILE FACTORY_GH_APP_PRIVATE_KEY \
  AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_SECURITY_TOKEN \
  GOOGLE_APPLICATION_CREDENTIALS CLOUDSDK_AUTH_ACCESS_TOKEN AZURE_CLIENT_SECRET \
  XAI_API_KEY FACTORY_CONTAINER_IMAGE FACTORY_CONTAINER_RUNTIME FACTORY_LLM
# shellcheck source=scripts/run-work-order.sh
source "$here/run-work-order.sh"

ROOT=$(mktemp -d)
trap 'rm -rf "$ROOT" "$HOME"' EXIT
ORIG_PATH=$PATH

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
assert_eq() { [[ "$1" == "$2" ]] || fail "expected [$2] got [$1]"; }
assert_contains() { [[ "$1" == *"$2"* ]] || fail "$3"; }
assert_not_contains() { [[ "$1" != *"$2"* ]] || fail "$3"; }

# Sentinel values stand in for the box's real secrets. They never appear in
# the output text of this suite, only in the paths and file contents below.
sentinel_xai="sentinel-221-xai-key"
sentinel_gh_token="sentinel-221-gh-token"
sentinel_github_token="sentinel-221-github-token"
sentinel_aws="sentinel-221-aws-secret"
sentinel_key="sentinel-221-app-key"
sentinel_gh_config="sentinel-221-gh-config"

empty_bin=$ROOT/empty-bin
mkdir -p "$empty_bin"
clone=$ROOT/clone
mkdir -p "$clone"
fenced_order=$ROOT/fenced-order.md
printf '%s\n' 'fenced order' > "$fenced_order"

# Network restriction (#382). Every build below names a restricted network, and
# the stub runtimes answer "network inspect" the way a real one does for an
# internal network. STUB_NET_MODE=external or missing makes them answer for an
# ordinary network, or for one that does not exist.
FACTORY_CONTAINER_NETWORK=factory-egress-test
export FACTORY_CONTAINER_NETWORK
network_stub() { # path: replace a do-nothing runtime stub with a network-aware one
  cat > "$1" << 'STUB'
#!/usr/bin/env bash
if [[ "${1:-}" == network && "${2:-}" == inspect ]]; then
  case "${STUB_NET_MODE:-internal}" in
    internal) printf '%s\n' '[{"name": "factory-egress-test", "internal": true}]' ;;
    external) printf '%s\n' '[{"name": "factory-egress-test", "internal": false}]' ;;
    *) exit 1 ;;
  esac
fi
exit 0
STUB
  chmod +x "$1"
}

# --- runtime and image selection -------------------------------------------

tname="no-runtime"
code=0
out=$(PATH="$empty_bin" FACTORY_CONTAINER_IMAGE=factory-bench:test \
  build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
assert_eq "$code" "9"
assert_contains "$out" "cannot start a container" "no-runtime error does not say it cannot start a container"
assert_contains "$out" "podman" "no-runtime error does not name the runtimes it tried"
assert_contains "$out" "FACTORY_CONTAINER_RUNTIME" "no-runtime error does not name the override"
[[ ${#container_cmd[@]} -eq 0 ]] || fail "container_cmd was built with no runtime"

tname="no-image"
podman_bin=$ROOT/podman-bin
mkdir -p "$podman_bin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$podman_bin/podman"
chmod +x "$podman_bin/podman"
network_stub "$podman_bin/podman"
code=0
out=$(PATH="$podman_bin:$ORIG_PATH" FACTORY_CONTAINER_IMAGE='' \
  build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
assert_eq "$code" "9"
assert_contains "$out" "cannot start a container" "no-image error does not say it cannot start a container"
assert_contains "$out" "FACTORY_CONTAINER_IMAGE" "no-image error does not name FACTORY_CONTAINER_IMAGE"

tname="runtime-override-missing"
code=0
out=$(PATH="$ORIG_PATH" FACTORY_CONTAINER_IMAGE=factory-bench:test \
  FACTORY_CONTAINER_RUNTIME=no-such-runtime-221 \
  build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
assert_eq "$code" "9"
assert_contains "$out" "cannot start a container" "missing override runtime does not say it cannot start a container"

# --- the runtime invocation itself ------------------------------------------

tname="build-command"
XAI_API_KEY=$sentinel_xai
export XAI_API_KEY
FACTORY_CONTAINER_IMAGE=factory-bench:test
unset FACTORY_CONTAINER_RUNTIME
PATH="$podman_bin:$ORIG_PATH"
export PATH
build_container_command "$clone" "$fenced_order"
assert_eq "${container_cmd[0]}" "podman"
assert_eq "${container_cmd[1]}" "run"
assert_eq "${container_cmd[${#container_cmd[@]}-1]}" "factory-bench:test"
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" "--volume $clone:$clone " "clone is not bind-mounted read-write at its host path"
assert_contains "$argv" "--volume $fenced_order:$fenced_order:ro " "fenced order is not bind-mounted read-only"
assert_contains "$argv" "--env HOME=/factory-home " "container HOME is not a fresh tmpfs path"
assert_contains "$argv" "--tmpfs /factory-home " "HOME tmpfs is missing"
assert_contains "$argv" "--env TMPDIR=/factory-tmp " "container TMPDIR is not a fresh tmpfs path"
assert_contains "$argv" "--tmpfs /factory-tmp " "TMPDIR tmpfs is missing"
assert_contains "$argv" " --env XAI_API_KEY " "XAI_API_KEY is not forwarded by name"
assert_not_contains "$argv" "XAI_API_KEY=" "XAI_API_KEY was forwarded with its value on argv"
assert_not_contains "$argv" "$sentinel_xai" "the XAI key value is on the runtime argv"
assert_not_contains "$argv" "$HOME" "the runtime argv names the box HOME"
assert_not_contains "$argv" "--always-approve" "the runtime argv still carries --always-approve"
[[ $(printf '%s\n' "${container_cmd[@]}" | grep -c -x -- '--volume') -eq 2 ]] \
  || fail "the runtime is given something other than exactly two bind mounts"
assert_contains "$argv" "--user $(id -u):$(id -g) " "podman does not run the child as the calling user"
assert_contains "$argv" "--userns keep-id " "podman would map the calling user to container root"

tname="runtime-override"
nerdctl_bin=$ROOT/nerdctl-bin
mkdir -p "$nerdctl_bin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$nerdctl_bin/nerdctl"
chmod +x "$nerdctl_bin/nerdctl"
network_stub "$nerdctl_bin/nerdctl"
FACTORY_CONTAINER_RUNTIME=nerdctl
export FACTORY_CONTAINER_RUNTIME
PATH="$nerdctl_bin:$ORIG_PATH"
export PATH
build_container_command "$clone" "$fenced_order"
assert_eq "${container_cmd[0]}" "nerdctl"
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" "--user $(id -u):$(id -g) " "docker/nerdctl does not run as the calling user"
assert_not_contains "$argv" "--userns" "docker/nerdctl was given podman's --userns"
unset FACTORY_CONTAINER_RUNTIME
PATH=$ORIG_PATH
export PATH

tname="runtime-absolute-podman"
podman_bin=$ROOT/podman-bin
mkdir -p "$podman_bin"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$podman_bin/podman"
chmod +x "$podman_bin/podman"
network_stub "$podman_bin/podman"
FACTORY_CONTAINER_RUNTIME=$podman_bin/podman
export FACTORY_CONTAINER_RUNTIME
build_container_command "$clone" "$fenced_order"
argv=$(printf '%s ' "${container_cmd[@]}")
# Podman runs as the calling user too, with keep-id so that user is not mapped
# to container root: Claude Code refuses to run with approval off as root (#427).
assert_contains "$argv" "--user $(id -u):$(id -g) " "an absolute podman path does not run as the calling user"
assert_contains "$argv" "--userns keep-id " "an absolute podman path would map the calling user to container root"
unset FACTORY_CONTAINER_RUNTIME

# --- the real launch, through a fake runtime -------------------------------
# The fake runtime records its argv, then runs the child command the way a
# container would: a fresh environment holding only the forwarded names (plus
# a deliberate worst-case leak of the scrub names), and stand-in directories
# for the two tmpfs mounts. The fake grok records what it can see.

tname="launch-through-container"
work=$ROOT/launch
mkdir -p "$work/bin"
cat > "$work/bin/podman" << 'MOCK'
#!/usr/bin/env bash
# Fake container runtime: record argv, then run the child command with a
# container-like environment and fresh stand-ins for the two tmpfs mounts.
if [[ "${1:-}" == network && "${2:-}" == inspect ]]; then
  printf '%s\n' '[{"name": "factory-egress-test", "internal": true}]'
  exit 0
fi
printf '%s\n' "$@" > "$FAKE_RUNTIME_ARGV"
envs=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    run | --rm | -i) shift ;;
    --volume)
      printf '%s\n' "$2" >> "$FAKE_RUNTIME_MOUNTS"
      shift 2
      ;;
    --env)
      envs+=("$2")
      shift 2
      ;;
    --tmpfs | --workdir | --user | --userns | --network | --label) shift 2 ;;
    *)
      shift
      break
      ;;
  esac
done
mkdir -p "$FAKE_HOME" "$FAKE_TMPDIR"
run_env=(
  env -i "PATH=$FAKE_CHILD_PATH" "HOME=$FAKE_HOME" "TMPDIR=$FAKE_TMPDIR"
  "GH_TOKEN=$FAKE_LEAK_GH_TOKEN" "GITHUB_TOKEN=$FAKE_LEAK_GITHUB_TOKEN"
  "FACTORY_GH_APP_KEY_FILE=$FAKE_LEAK_KEY_FILE" "AWS_SECRET_ACCESS_KEY=$FAKE_LEAK_AWS"
  "SSH_AUTH_SOCK=$FAKE_LEAK_SSH" "GIT_ASKPASS=$FAKE_LEAK_ASKPASS"
)
for name in "${envs[@]}"; do
  case "$name" in
    HOME=* | TMPDIR=*) continue ;;
    *=*) run_env+=("$name") ;;
    *)
      if [[ -n ${!name:-} ]]; then run_env+=("$name=${!name}"); fi
      ;;
  esac
done
# Harness plumbing: the fake grok's recording paths, not container settings.
run_env+=("FAKE_GROK_ARGV=$FAKE_GROK_ARGV" "FAKE_GROK_ENV=$FAKE_GROK_ENV"
  "FAKE_GROK_GH_CONFIG=$FAKE_GROK_GH_CONFIG")
exec "${run_env[@]}" "$@"
MOCK
cat > "$work/bin/grok" << 'MOCK'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$FAKE_GROK_ARGV"
env > "$FAKE_GROK_ENV"
if [[ -f "$HOME/.config/gh/hosts.yml" ]]; then
  printf '%s\n' readable > "$FAKE_GROK_GH_CONFIG"
else
  printf '%s\n' hidden > "$FAKE_GROK_GH_CONFIG"
fi
printf '%s\n' '{"stopReason":"end_turn"}'
MOCK
chmod +x "$work/bin/podman" "$work/bin/grok"

dir=$work/clone
clone=$dir
mkdir -p "$dir"
printf '%s\n' 'clone file' > "$dir/file.txt"
fenced_order=$work/fenced-order.md
printf '%s\n' 'fenced order' > "$fenced_order"
rules=$work/AGENTS.md
printf '%s\n' 'rules' > "$rules"
gh_config_dir=$work/ghconfig
mkdir -p "$gh_config_dir"
key_file=$work/app-key.pem
printf '%s\n' "$sentinel_key" > "$key_file"
mkdir -p "$HOME/.config/gh"
printf '%s\n' "$sentinel_gh_config" > "$HOME/.config/gh/hosts.yml"

# Extract the whole launch from main's source (declare -f strips comments and
# joins the continuations, so the prefix and the grok argv are one line).
main_src=$(declare -f main)
launch=$(printf '%s\n' "$main_src" | awk '/container_cmd\[@\]/ {on=1} on {print} on && />/ {exit}')
[[ -n "$launch" ]] || fail "could not extract the container launch from main"
assert_contains "$launch" "grok --no-auto-update" "the extracted launch does not run grok"
assert_not_contains "$launch" "--always-approve" "the grok argv still carries --always-approve"
assert_contains "$launch" "--sandbox workspace" "the grok argv lost --sandbox workspace"
assert_contains "$launch" "--disable-web-search" "the grok argv lost --disable-web-search"
assert_contains "$launch" "'Bash(git push*)'" "the grok argv lost the git push deny"
assert_contains "$launch" "'Bash(gh *)'" "the grok argv lost the gh deny"
assert_contains "$launch" "-u GIT_ASKPASS" "the grok argv lost the GIT_ASKPASS scrub"
assert_contains "$launch" "-u SSH_AUTH_SOCK" "the grok argv lost the SSH_AUTH_SOCK scrub"

(
  PATH="$work/bin:$ORIG_PATH"
  export PATH
  FAKE_RUNTIME_ARGV=$work/runtime-argv.txt
  FAKE_RUNTIME_MOUNTS=$work/runtime-mounts.txt
  FAKE_CHILD_PATH="$work/bin:$ORIG_PATH"
  FAKE_HOME=$work/container-home
  FAKE_TMPDIR=$work/container-tmp
  FAKE_GROK_ARGV=$work/grok-argv.txt
  FAKE_GROK_ENV=$work/grok-env.txt
  FAKE_GROK_GH_CONFIG=$work/grok-gh-config.txt
  FAKE_LEAK_GH_TOKEN=$sentinel_gh_token
  FAKE_LEAK_GITHUB_TOKEN=$sentinel_github_token
  FAKE_LEAK_KEY_FILE=$key_file
  FAKE_LEAK_AWS=$sentinel_aws
  FAKE_LEAK_SSH=$work/ssh-agent.sock
  FAKE_LEAK_ASKPASS=$work/askpass
  export FAKE_RUNTIME_ARGV FAKE_RUNTIME_MOUNTS FAKE_CHILD_PATH FAKE_HOME \
    FAKE_TMPDIR FAKE_GROK_ARGV FAKE_GROK_ENV FAKE_GROK_GH_CONFIG \
    FAKE_LEAK_GH_TOKEN FAKE_LEAK_GITHUB_TOKEN FAKE_LEAK_KEY_FILE FAKE_LEAK_AWS \
    FAKE_LEAK_SSH FAKE_LEAK_ASKPASS
  XAI_API_KEY=$sentinel_xai
  export XAI_API_KEY
  export GH_TOKEN=$sentinel_gh_token GITHUB_TOKEN=$sentinel_github_token
  export FACTORY_GH_APP_KEY_FILE=$key_file
  export AWS_SECRET_ACCESS_KEY=$sentinel_aws
  export SSH_AUTH_SOCK=$work/ssh-agent.sock GIT_ASKPASS=$work/askpass
  FACTORY_CONTAINER_IMAGE=factory-bench:test
  unset FACTORY_CONTAINER_RUNTIME
  build_container_command "$dir" "$fenced_order"
  status=0
  eval "$launch"
  printf '%s\n' "$status" > "$work/status.txt"
) || fail "the container launch did not run"

assert_eq "$(cat "$work/status.txt")" "0"
runtime_argv=$(tr '\n' ' ' < "$work/runtime-argv.txt")
grok_argv=$(tr '\n' ' ' < "$work/grok-argv.txt")
grok_env=$(cat "$work/grok-env.txt")

assert_contains "$runtime_argv" "factory-bench:test" "the runtime was not given the image"
assert_contains "$runtime_argv" "$clone:$clone" "the runtime argv lost the clone mount"
assert_contains "$runtime_argv" "$fenced_order:$fenced_order:ro" "the runtime argv lost the read-only order mount"
assert_contains "$(cat "$work/runtime-mounts.txt")" "$clone:$clone" "the clone was not bind-mounted"
assert_contains "$(cat "$work/runtime-mounts.txt")" "$fenced_order:$fenced_order:ro" "the order was not bind-mounted read-only"
for secret in "$sentinel_xai" "$sentinel_gh_token" "$sentinel_github_token" "$sentinel_aws" "$sentinel_key"; do
  assert_not_contains "$runtime_argv" "$secret" "a secret value is on the runtime argv"
done
assert_not_contains "$runtime_argv" "$HOME" "the runtime argv names the box HOME"
assert_not_contains "$runtime_argv" "$key_file" "the runtime argv names the App key file"

assert_contains "$grok_argv" "--sandbox workspace" "grok lost --sandbox workspace"
assert_contains "$grok_argv" "--disable-web-search" "grok lost --disable-web-search"
assert_contains "$grok_argv" "Bash(git push*)" "grok lost the git push deny"
assert_contains "$grok_argv" "Bash(gh *)" "grok lost the gh deny"
assert_contains "$grok_argv" "--prompt-file $fenced_order" "grok did not read the fenced order"
assert_not_contains "$grok_argv" "--always-approve" "grok still runs with --always-approve"

assert_contains "$grok_env" "XAI_API_KEY=$sentinel_xai" "the XAI key was not forwarded by name"
for scrub_name in GH_TOKEN GITHUB_TOKEN FACTORY_GH_APP_KEY_FILE AWS_SECRET_ACCESS_KEY \
  SSH_AUTH_SOCK GIT_ASKPASS; do
  assert_not_contains "$grok_env" "$scrub_name=" "the env scrub did not unset $scrub_name"
done
assert_not_contains "$grok_env" "$sentinel_gh_token" "the gh token value reached grok"
assert_not_contains "$grok_env" "$sentinel_aws" "the AWS secret value reached grok"
assert_not_contains "$grok_env" "$sentinel_gh_config" "the box gh config reached grok"
assert_contains "$grok_env" "HOME=$work/container-home" "grok's HOME is not the container's fresh directory"
assert_not_contains "$grok_env" "HOME=$HOME" "grok's HOME is the box HOME"
assert_eq "$(cat "$work/grok-gh-config.txt")" "hidden"

# --- network restriction (#382) ---------------------------------------------

PATH="$podman_bin:$ORIG_PATH"
export PATH
FACTORY_CONTAINER_IMAGE=factory-bench:test
unset FACTORY_CONTAINER_RUNTIME FACTORY_CONTAINER_PROXY

tname="network-on-argv"
build_container_command "$clone" "$fenced_order"
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" " --network factory-egress-test " "the runtime argv does not carry the restricted network"
assert_eq "${container_cmd[${#container_cmd[@]}-1]}" "factory-bench:test"
assert_not_contains "$argv" "_PROXY=" "proxy variables were set with no FACTORY_CONTAINER_PROXY"

tname="network-unset"
code=0
out=$(FACTORY_CONTAINER_NETWORK='' build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
assert_eq "$code" "9"
assert_contains "$out" "cannot start a container" "unset-network error does not say it cannot start a container"
assert_contains "$out" "FACTORY_CONTAINER_NETWORK" "unset-network error does not name FACTORY_CONTAINER_NETWORK"

tname="network-unrestricted-names"
for net in host bridge default private podman slirp4netns pasta; do
  code=0
  out=$(FACTORY_CONTAINER_NETWORK=$net build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
  assert_eq "$code" "9"
  assert_contains "$out" "does not restrict egress" "network $net was not refused as unrestricted"
done

tname="network-not-a-name"
for net in 'container:other' 'ns:/proc/1/ns/net' 'a b' '--privileged'; do
  code=0
  out=$(FACTORY_CONTAINER_NETWORK=$net build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
  assert_eq "$code" "9"
  assert_contains "$out" "not a network name" "network value [$net] was not refused"
done

tname="network-missing"
code=0
out=$(STUB_NET_MODE=missing build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
assert_eq "$code" "9"
assert_contains "$out" "was not found" "a missing network did not stop the run"

tname="network-not-internal"
code=0
out=$(STUB_NET_MODE=external build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
assert_eq "$code" "9"
assert_contains "$out" "is not internal" "a network with a route out did not stop the run"

tname="network-none"
FACTORY_CONTAINER_NETWORK=none
build_container_command "$clone" "$fenced_order"
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" " --network none " "network none is not passed to the runtime"
FACTORY_CONTAINER_NETWORK=factory-egress-test

tname="proxy-forwarded"
FACTORY_CONTAINER_PROXY=http://factory-proxy:3128
export FACTORY_CONTAINER_PROXY
build_container_command "$clone" "$fenced_order"
argv=$(printf '%s ' "${container_cmd[@]}")
for name in HTTPS_PROXY HTTP_PROXY https_proxy http_proxy; do
  assert_contains "$argv" " --env $name=http://factory-proxy:3128 " "$name is not set to the proxy"
done
assert_contains "$argv" " --network factory-egress-test " "the proxy case lost the restricted network"
assert_eq "${container_cmd[${#container_cmd[@]}-1]}" "factory-bench:test"

tname="proxy-refused"
for proxy in 'http://user:secret@factory-proxy:3128' 'socks5://factory-proxy:1080' 'factory-proxy:3128'; do
  code=0
  out=$(FACTORY_CONTAINER_PROXY=$proxy build_container_command "$clone" "$fenced_order" 2>&1) || code=$?
  assert_eq "$code" "9"
  assert_contains "$out" "FACTORY_CONTAINER_PROXY must be" "proxy value was not refused"
  assert_not_contains "$out" "secret" "the refused proxy value was printed"
done
unset FACTORY_CONTAINER_PROXY

tname="launch-carries-network"
grep -qx -- '--network' "$work/runtime-argv.txt" || fail "the real launch did not pass --network to the runtime"
grep -qx -- 'factory-egress-test' "$work/runtime-argv.txt" || fail "the real launch did not name the restricted network"

# --- every back-end is wrapped (#388) ---------------------------------------
tname="backend-credentials"
unset FACTORY_CONTAINER_RUNTIME
PATH="$podman_bin:$ORIG_PATH"
export PATH
FACTORY_CONTAINER_NETWORK=factory-egress-test
CLAUDE_CODE_OAUTH_TOKEN=sentinel-388-claude OPENCODE_API_KEY=sentinel-388-opencode
export CLAUDE_CODE_OAUTH_TOKEN OPENCODE_API_KEY
build_container_command "$clone" "$fenced_order" claude
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" " --env CLAUDE_CODE_OAUTH_TOKEN " "claude's credential is not forwarded by name"
assert_not_contains "$argv" "XAI_API_KEY" "claude's container gets the grok key"
assert_not_contains "$argv" "OPENCODE_API_KEY" "claude's container gets the opencode key"
assert_not_contains "$argv" "sentinel-388" "a credential value is on the runtime argv"
assert_contains "$argv" " --network factory-egress-test " "claude's container lost the restricted network"
build_container_command "$clone" "$fenced_order" opencode
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" " --env OPENCODE_API_KEY " "opencode's credential is not forwarded by name"
assert_not_contains "$argv" "CLAUDE_CODE_OAUTH_TOKEN" "opencode's container gets the claude token"
assert_not_contains "$argv" "XAI_API_KEY" "opencode's container gets the grok key"
assert_not_contains "$argv" "sentinel-388" "a credential value is on the runtime argv"
assert_contains "$argv" " --network factory-egress-test " "opencode's container lost the restricted network"
assert_eq "${container_cmd[${#container_cmd[@]}-1]}" "factory-bench:test"
unset CLAUDE_CODE_OAUTH_TOKEN OPENCODE_API_KEY

# The opencode builder's config goes in by name only (#628); other back-ends never get it.
tname="opencode-config-by-name"
# shellcheck disable=SC2089 # JSON text, not shell words
OPENCODE_CONFIG_CONTENT='{"provider":{"ollama":{"options":{"apiKey":"sentinel-628"}}}}'
# shellcheck disable=SC2090 # exported as one string on purpose
export OPENCODE_CONFIG_CONTENT
build_container_command "$clone" "$fenced_order" opencode
argv=$(printf '%s ' "${container_cmd[@]}")
assert_contains "$argv" " --env OPENCODE_CONFIG_CONTENT " "opencode's config is not forwarded by name"
assert_not_contains "$argv" "sentinel-628" "the opencode config value is on the runtime argv"
build_container_command "$clone" "$fenced_order" claude
argv=$(printf '%s ' "${container_cmd[@]}")
assert_not_contains "$argv" "OPENCODE_CONFIG_CONTENT" "claude's container gets the opencode config"
unset OPENCODE_CONFIG_CONTENT

tname="every-backend-wrapped"
main_src=$(declare -f main)
# shellcheck disable=SC2016  # literal source text, not expansion
[[ "$main_src" == *'build_container_command "$dir" "$fenced_order" "$llm_backend"'* ]] \
  || fail "main does not build the container for every back-end"
# shellcheck disable=SC2016  # literal source text, not expansion
[[ "$main_src" != *'if [[ "$llm_backend" == "grok" ]]; then
    build_container_command'* ]] || fail "the container is still grok-only"
opencode_src=$(declare -f run_opencode_builder)
claude_start=$(printf '%s\n' "$main_src" | grep -c 'container_cmd\[@\]') || true
[[ "$claude_start" -ge 2 ]] || fail "main does not prefix both the grok and claude children with the container"
# shellcheck disable=SC2016  # literal source text, not expansion
[[ "$opencode_src" == *'"${container_cmd[@]}"'* ]] || fail "the opencode child is not prefixed with the container"

# --- container name and labels (#641) ----------------------------------------
tname="the builder container is named and labelled"
named_order=$ROOT/named-order.md
printf -- '---\nrepo: adamsuk/software-factory\nissue: 641\n---\nbody\n' > "$named_order"
FACTORY_MODEL=test-model build_container_command "$clone" "$named_order"
argv=" $(printf '%s ' "${container_cmd[@]}")"
re=' --name factory-build-software-factory-641-[0-9]{8}T[0-9]{6} '
[[ "$argv" =~ $re ]] || fail "no readable --name: $argv"
for l in factory.station=1 factory.kind=build factory.repo=adamsuk/software-factory factory.ref=641 \
  factory.provider=grok factory.model=test-model; do
  assert_contains "$argv" " --label $l " "missing label $l"
done
re=' --label factory.started=[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z '
[[ "$argv" =~ $re ]] || fail "no factory.started label"
build_container_command "$clone" "$named_order"
assert_contains " $(printf '%s ' "${container_cmd[@]}")" " --label factory.model= " "factory.model not empty when unset"

tname="a station container name is valid for unusual input"
container_identity triage "owner/my.repo.name" "" grok
assert_eq "${container_id_args[1]}" "${container_id_args[1]//[^a-zA-Z0-9_.-]/}"
[[ "${container_id_args[1]}" == factory-station-* ]] || fail "empty ref: ${container_id_args[1]}"
container_identity triage "owner/my.repo name!" 12 grok
re='^factory-triage-my\.repo-name--12-[0-9]{8}T[0-9]{6}$'
[[ "${container_id_args[1]}" =~ $re ]] || fail "dotted repo: ${container_id_args[1]}"
container_identity review "o/$(printf 'x%.0s' {1..300})" 7 grok
((${#container_id_args[1]} < 128)) || fail "name too long"
re='^[a-zA-Z0-9][a-zA-Z0-9_.-]*$'
[[ "${container_id_args[1]}" =~ $re ]] || fail "invalid name"

echo "ok: container bench tests passed"
