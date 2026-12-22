#!/usr/bin/env bash
# Tests for the watcher compose project (#569): containers/watcher/. What can
# run without real credentials runs here; checks that need Docker or the
# network are skipped with a "skip:" line when they cannot run.
#
#   FACTORY_TEST_LIVE=1 scripts/test-watcher-compose.sh
# adds the three proxy checks of docs/runbooks/station-container.md section 3,
# run from inside the sidecar of a project that is already up (needs the network).
set -euo pipefail

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
root_dir=$(cd "$here/.." && pwd)
wdir="$root_dir/containers/watcher"
compose="$wdir/compose.yaml"
build_script="$root_dir/scripts/build-station-image.sh"
work=$(mktemp -d)
env_made=0
cleanup() {
  rm -rf "$work"
  if [[ $env_made -eq 1 ]]; then rm -f "$wdir/.env"; fi
}
trap cleanup EXIT

tname="startup"
fail() { echo "FAIL ($tname): $*" >&2; exit 1; }
pass() { echo "ok: $tname"; }
skip() { echo "skip: $tname: $*"; }

tname="the project's files exist"
for f in compose.yaml Containerfile entrypoint.sh dind-setup.sh .env.example .gitignore; do
  [[ -f "$wdir/$f" ]] || fail "missing containers/watcher/$f"
done
[[ -x "$wdir/entrypoint.sh" && -x "$wdir/dind-setup.sh" ]] || fail "a script is not executable"
pass

tname="every service restarts unless stopped and nothing mounts the docker socket"
python3 -I - "$compose" << 'PY' || fail "compose.yaml structure"
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
services = doc["services"]
for name in ("dind", "dind-setup", "watcher-main", "watcher-build"):
    assert name in services, f"service {name} missing"
for name, svc in services.items():
    assert svc.get("restart") == "unless-stopped", f"{name}: restart is not unless-stopped"
    for vol in svc.get("volumes", []):
        text = vol if isinstance(vol, str) else str(vol.get("source", "")) + str(vol.get("target", ""))
        assert "docker.sock" not in text, f"{name} mounts the docker socket"
    if name != "dind":
        assert not svc.get("privileged"), f"{name} is privileged"
assert services["dind"].get("privileged") is True, "dind is not privileged"
lanes = {n: services[n]["environment"]["LANE"] for n in ("watcher-main", "watcher-build")}
assert lanes == {"watcher-main": "main", "watcher-build": "build"}, lanes
for n in ("watcher-main", "watcher-build"):
    env = services[n]["environment"]
    assert env["DOCKER_HOST"] == "tcp://dind:2375", "watcher does not use the sidecar"
    assert env["FACTORY_CONTAINER_RUNTIME"] == "docker"
    assert env["FACTORY_CONTAINER_NETWORK"] == "factory-egress"
    assert "factory-egress-proxy" in env["FACTORY_CONTAINER_PROXY"]
PY
if grep -v '^[[:space:]]*#' "$compose" "$wdir"/*.sh | grep -q 'docker\.sock'; then
  fail "docker.sock is named outside a comment"
fi
pass

tname="compose.yaml passes the per-kind model and single-run settings to both lanes (#617)"
python3 -I - "$compose" << 'PY' || fail "compose.yaml does not pass the #617 variables to both lanes"
import sys, yaml
doc = yaml.safe_load(open(sys.argv[1]))
names = ["FACTORY_MODEL"] + ["FACTORY_MODEL_" + k for k in ("BUILD", "FIX", "CONFLICT", "REVIEW", "TRIAGE", "PLAN", "FOREMAN")]
names += ["FACTORY_SINGLE_AGENT_RUN", "FACTORY_AGENT_LOCK_WAIT"]
for lane in ("watcher-main", "watcher-build"):
    env = doc["services"][lane]["environment"]
    for n in names:
        assert n in env, f"{lane}: {n} is not passed through"
        assert env[n] == "${%s:-}" % n, f"{lane}: {n} is not an empty-by-default pass-through: {env[n]}"
PY
pass

tname=".env.example lists every variable by name with no values"
names=$(grep -v '^[[:space:]]*#' "$wdir/.env.example" | grep -v '^[[:space:]]*$')
if printf '%s\n' "$names" | grep -E -v '^[A-Z][A-Z0-9_]*=$' > /dev/null; then
  fail ".env.example has a line that is not NAME= with an empty value"
fi
# Every ${VAR} the compose file interpolates is listed.
# shellcheck disable=SC2016  # literal ${ in the patterns
for v in $(grep -o '\${[A-Z_]*' "$compose" | tr -d '${' | sort -u); do
  printf '%s\n' "$names" | grep -q "^${v}=\$" || fail "$v is used in compose.yaml but not listed in .env.example"
done
for v in FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_HOST_FILE FACTORY_HOME_REPO XAI_API_KEY CLAUDE_CODE_OAUTH_TOKEN; do
  printf '%s\n' "$names" | grep -q "^${v}=\$" || fail "$v is not listed in .env.example"
done
grep -q -E '^\.env$' "$wdir/.gitignore" || fail ".env is not git-ignored"
pass

tname="docker compose config succeeds with only .env.example copied to .env"
if command -v docker > /dev/null 2>&1 && docker compose version > /dev/null 2>&1; then
  if [[ ! -e "$wdir/.env" ]]; then
    cp "$wdir/.env.example" "$wdir/.env"
    env_made=1
  fi
  docker compose -f "$compose" config > /dev/null || fail "docker compose config failed"
  pass
else
  skip "docker compose is not installed"
fi

tname="the Containerfile holds no credential and its pins match build-station-image.sh"
cf="$wdir/Containerfile"
if grep -v '^[[:space:]]*#' "$cf" | grep -E -i -q 'TOKEN|API_KEY|SECRET|hosts\.yml|\.config/gh|\.credentials|\.pem'; then
  fail "the Containerfile sets or copies a credential"
fi
if grep -E '^(COPY|ADD) ' "$cf" | grep -E -v '^COPY (scripts|adapters|stations|agents|containers) /opt/software-factory/' > /dev/null; then
  fail "the Containerfile copies something other than the factory's own directories"
fi
for tool in bash curl git jq openssl python3 python3-yaml docker-cli docker-buildx; do
  grep -E -q "(^|[[:space:]])${tool}([[:space:]]|\$)" "$cf" || fail "$tool is not installed"
done
for key in GH_VERSION GH_SHA256; do
  want=$(sed -n "s/^${key}=\"\\(.*\\)\"\$/\\1/p" "$build_script")
  got=$(sed -n "s/^ARG ${key}=\\(.*\\)\$/\\1/p" "$cf")
  [[ -n $want && $want == "$got" ]] || fail "$key differs from build-station-image.sh"
done
want=$(sed -n 's/^STATION_BASE_IMAGE="\(.*\)"$/\1/p' "$build_script")
got=$(sed -n 's/^ARG BASE_IMAGE=\(.*\)$/\1/p' "$cf")
[[ $want == "$got" && $got =~ @sha256:[0-9a-f]{64}$ ]] || fail "the base image is not the station's digest-pinned one"
ver=$(sed -n 's/^CLAUDE_CODE_VERSION="\(.*\)"$/\1/p' "$build_script")
gh_ver=$(sed -n 's/^GH_VERSION="\(.*\)"$/\1/p' "$build_script")
oc_ver=$(sed -n 's/^OPENCODE_VERSION="\(.*\)"$/\1/p' "$build_script")
[[ -n $oc_ver ]] || fail "build-station-image.sh pins no OPENCODE_VERSION"
grep -E -q '^ARG OPENCODE_VERSION$' "$here/../containers/station/Containerfile" || fail "the station Containerfile does not take OPENCODE_VERSION"
# shellcheck disable=SC2016
grep -F -q 'opencode-ai@${OPENCODE_VERSION}' "$here/../containers/station/Containerfile" || fail "the station Containerfile does not install the pinned opencode"
grep -F -q "claude-${ver}-opencode-${oc_ver}-gh-${gh_ver}" "$compose" || fail "compose.yaml names a different station image than build-station-image.sh builds"
pass

tname="the built image holds no credential"
if command -v docker > /dev/null 2>&1 && docker image inspect localhost/factory-watcher:1 > /dev/null 2>&1; then
  img=localhost/factory-watcher:1
  if docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$img" | grep -E -i -q 'TOKEN|KEY|SECRET|PASSWORD'; then
    fail "the image's environment holds a credential-looking variable"
  fi
  found=$(docker run --rm --entrypoint sh "$img" -c 'find /root /home -type f 2>/dev/null | grep -E "hosts\.yml|\.pem$|auth\.json|\.credentials|\.netrc|\.git-credentials" || true')
  [[ -z $found ]] || fail "credential-looking files in the image: $found"
  pass
else
  skip "image localhost/factory-watcher:1 is not built (docker compose build, then rerun)"
fi

# --- the entrypoint, with fake helpers --------------------------------------
fake="$work/root"
mkdir -p "$fake/scripts/watcher" "$work/key"
printf 'not a real key\n' > "$work/key/app.pem"
cat > "$fake/scripts/gh-app-token.sh" << 'FAKE'
#!/usr/bin/env bash
printf '%s\n' "${FAKE_TOKEN-ghs_fake}"
FAKE
cat > "$fake/scripts/watcher-preflight.sh" << 'FAKE'
#!/usr/bin/env bash
echo preflight >> "$FAKE_LOG"
exit "${FAKE_PREFLIGHT_EXIT:-0}"
FAKE
cat > "$fake/scripts/watcher/watch.sh" << 'FAKE'
#!/usr/bin/env bash
printf 'watch lane=%s token_prefix=%s\n' "$LANE" "${GH_TOKEN:0:4}" >> "$FAKE_LOG"
git config --get-all credential.https://github.com.helper > "$FAKE_LOG.helper" 2>&1 || true
git config --get-all user.name > "$FAKE_LOG.opcfg" 2>&1 || true
printf '%s <%s> / %s <%s>\n' "${GIT_AUTHOR_NAME-}" "${GIT_AUTHOR_EMAIL-}" "${GIT_COMMITTER_NAME-}" "${GIT_COMMITTER_EMAIL-}" > "$FAKE_LOG.ident"
FAKE
chmod +x "$fake"/scripts/*.sh "$fake"/scripts/watcher/*.sh

# run_entry NAME=value...: runs the entrypoint in a clean environment and
# prints its exit code. Output goes to $work/out, the fakes' trace to $work/log.
run_entry() {
  local code
  : > "$work/log"
  set +e
  env -i PATH="$PATH" HOME="$work" FAKE_LOG="$work/log" FACTORY_REPO_ROOT="$fake" \
    FACTORY_HOME="$work/home" "$@" bash "$wdir/entrypoint.sh" > "$work/out" 2>&1
  code=$?
  set -e
  echo "$code"
}
good=(FACTORY_GH_APP_ID=1 FACTORY_GH_APP_INSTALLATION_ID=2 "FACTORY_GH_APP_KEY_FILE=$work/key/app.pem" LANE=build)

tname="the entrypoint starts the lane with the bot token after the preflight"
[[ $(run_entry "${good[@]}") -eq 0 ]] || {
  cat "$work/out" >&2
  fail "good settings did not start"
}
[[ $(cat "$work/log") == $'preflight\nwatch lane=build token_prefix=ghs_' ]] || fail "unexpected sequence: $(cat "$work/log")"
pass

for lane in main build; do
  tname="the $lane lane gets the factory-watch git identity (#581)"
  [[ $(run_entry "${good[@]}" LANE=$lane) -eq 0 ]] || fail "start failed"
  want="factory-watch <factory-watch@users.noreply.github.com> / factory-watch <factory-watch@users.noreply.github.com>"
  [[ $(cat "$work/log.ident") == "$want" ]] || fail "identity: $(cat "$work/log.ident")"
  pass
done

tname="an identity the operator set is kept (#581)"
[[ $(run_entry "${good[@]}" GIT_AUTHOR_NAME=Op GIT_AUTHOR_EMAIL=op@example.com) -eq 0 ]] || fail "start failed"
[[ $(cat "$work/log.ident") == "Op <op@example.com> / Op <op@example.com>" ]] || fail "identity: $(cat "$work/log.ident")"
pass

for lane in main build; do
  tname="the $lane lane's git uses gh as the credential helper (#591)"
  [[ $(run_entry "${good[@]}" LANE=$lane) -eq 0 ]] || fail "start failed"
  [[ $(cat "$work/log.helper") == "!gh auth git-credential" ]] || fail "helper: $(cat "$work/log.helper")"
  pass
done

tname="operator GIT_CONFIG_* entries are kept next to the credential helper (#591)"
[[ $(run_entry "${good[@]}" GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=user.name GIT_CONFIG_VALUE_0=Operator) -eq 0 ]] || fail "start failed"
[[ $(cat "$work/log.opcfg") == Operator ]] || fail "operator entry lost: $(cat "$work/log.opcfg")"
[[ $(cat "$work/log.helper") == "!gh auth git-credential" ]] || fail "helper: $(cat "$work/log.helper")"
pass

tname="the credential helper config holds no token and writes no file (#591)"
[[ $(run_entry "${good[@]}" FAKE_TOKEN=ghs_secretvalue) -eq 0 ]] || fail "start failed"
if grep -q ghs_secretvalue "$work/out" "$work/log.helper"; then fail "the token reached the helper config or output"; fi
[[ ! -e "$work/.gitconfig" && ! -e "$work/.git-credentials" ]] || fail "a git config file was written"
pass

for name in FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE; do
  tname="the entrypoint exits non-zero when $name is unset"
  args=()
  for kv in "${good[@]}"; do [[ $kv == "$name="* ]] || args+=("$kv"); done
  code=$(run_entry "${args[@]}")
  [[ $code -ne 0 ]] || fail "started without $name"
  grep -q "$name" "$work/out" || fail "the message does not name $name"
  [[ ! -s "$work/log" ]] || fail "something ran: $(cat "$work/log")"
  pass
done

tname="the entrypoint refuses a token that is not an installation token"
code=$(run_entry "${good[@]}" FAKE_TOKEN=ghp_personal)
[[ $code -ne 0 && ! -s "$work/log" ]] || fail "started with a personal-looking token"
if grep -q ghp_ "$work/out"; then fail "the token was printed"; fi
code=$(run_entry "${good[@]}" FAKE_TOKEN=)
[[ $code -ne 0 && ! -s "$work/log" ]] || fail "started with no token"
pass

tname="a preflight failure stops the entrypoint non-zero before the lane"
code=$(run_entry "${good[@]}" FAKE_PREFLIGHT_EXIT=1)
[[ $code -ne 0 ]] || fail "started after a failed preflight"
[[ $(cat "$work/log") == preflight ]] || fail "the lane started: $(cat "$work/log")"
pass

tname="a personal GH_TOKEN in the environment is not used"
code=$(run_entry "${good[@]}" GH_TOKEN=ghp_personal FAKE_TOKEN=ghs_bot)
[[ $code -eq 0 ]] || fail "start failed"
grep -q 'token_prefix=ghs_' "$work/log" || fail "the personal token reached the lane"
pass

tname="the entrypoint never logs in or reads a gh config"
if grep -v '^[[:space:]]*#' "$wdir/entrypoint.sh" | grep -E -q 'gh auth login|hosts\.yml|\.config/gh|gh auth token'; then
  fail "entrypoint.sh logs in or reads a gh config"
fi
if grep -E -q '\.config/gh|hosts\.yml' "$compose"; then fail "compose.yaml mounts a gh config"; fi
pass

# --- FACTORY_EGRESS_ALLOW_EXTRA (#596) ---------------------------------------
tname="dind-setup appends FACTORY_EGRESS_ALLOW_EXTRA to the proxy allowlist"
grep -q 'FACTORY_EGRESS_ALLOW_EXTRA' "$wdir/.env.example" || fail ".env.example does not list FACTORY_EGRESS_ALLOW_EXTRA"
# shellcheck disable=SC2016 # a literal compose interpolation
grep -qF 'FACTORY_EGRESS_ALLOW_EXTRA: ${FACTORY_EGRESS_ALLOW_EXTRA:-}' "$compose" || fail "compose.yaml does not pass FACTORY_EGRESS_ALLOW_EXTRA to dind-setup"
dlog="$work/docker.log"
mkdir -p "$work/dbin"
cat > "$work/dbin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$DLOG"
if [[ $1 == cp ]]; then cp "$2" "$DCOPIED"; fi
exit 0
FAKE
chmod +x "$work/dbin/docker"
run_start_proxy() { # extra entries (may be empty)
  : > "$dlog"
  rm -f "$work/copied"
  (
    # shellcheck disable=SC2030 # only this subshell gets the fake
    export PATH="$work/dbin:$PATH" DLOG="$dlog" DCOPIED="$work/copied" DOCKER_HOST=tcp://fake:2375
    export FACTORY_REPO_ROOT="$root_dir"
    cd "$root_dir" # names like adapters and containers, for a glob to match
    if [[ -n $1 ]]; then export FACTORY_EGRESS_ALLOW_EXTRA="$1"; else unset FACTORY_EGRESS_ALLOW_EXTRA; fi
    # shellcheck source=containers/watcher/dind-setup.sh disable=SC1091 # not in the scripts/*.sh input list
    source "$wdir/dind-setup.sh"
    start_proxy
  ) || fail "dind-setup start_proxy failed"
}
run_start_proxy ""
[[ ! -e $work/copied ]] || fail "an empty FACTORY_EGRESS_ALLOW_EXTRA changed the allowlist"
grep -q '^docker run -d --name factory-egress-proxy' "$dlog" || fail "the proxy is not started as before"
run_start_proxy '^192\.168\.1\.50$ ^ollama\.lan$'
[[ -f $work/copied ]] || fail "no allowlist was copied into the proxy"
grep -qx '\^192\\\.168\\\.1\\\.50\$' "$work/copied" || fail "the first extra entry is missing: $(cat "$work/copied")"
grep -qx '\^ollama\\\.lan\$' "$work/copied" || fail "the second extra entry is missing"
while IFS= read -r line; do
  grep -qxF -- "$line" "$work/copied" || fail "default entry lost: $line"
done < "$root_dir/containers/egress-proxy/allowlist.txt"
run_start_proxy '[ac]* ^lan\.host$'
grep -qxF -- '[ac]*' "$work/copied" || fail "an ERE with glob characters was not written as given: $(tail -n 3 "$work/copied")"
grep -qx 'adapters' "$work/copied" && fail "an ERE was expanded against file names"
grep -qx '\^lan\\\.host\$' "$work/copied" || fail "the entry after a glob-like one is missing"
cp_line=$(grep -n '^docker cp' "$dlog" | cut -d: -f1)
start_line=$(grep -n '^docker start' "$dlog" | cut -d: -f1)
[[ -n $cp_line && -n $start_line && $cp_line -lt $start_line ]] || fail "the allowlist is not in place before the proxy starts"
pass

# --- the sidecar's daemon is out of reach of station containers --------------
tname="the dind entrypoint firewalls the daemon port before the daemon starts"
gbin="$work/gbin"
mkdir -p "$gbin"
cat > "$gbin/iptables" << 'FAKE'
#!/usr/bin/env bash
if [[ $1 == -A ]]; then
  echo "${0##*/} $*" >> "$GLOG"
  [[ ${0##*/} != "${GFAIL:-}" ]] || exit 1
fi
FAKE
cp "$gbin/iptables" "$gbin/ip6tables"
printf '#!/usr/bin/env bash\nexit 0\n' > "$gbin/modprobe"
# shellcheck disable=SC2016 # expanded by the fake
printf '#!/usr/bin/env bash\necho "dockerd $*" >> "$GLOG"\n' > "$gbin/dockerd-entrypoint.sh"
chmod +x "$gbin"/*
python3 -I - "$compose" > "$work/guard.sh" << 'PY' || fail "the dind service has no sh -euc entrypoint"
import sys, yaml
entry = yaml.safe_load(open(sys.argv[1]))["services"]["dind"]["entrypoint"]
assert entry[:2] == ["sh", "-euc"] and len(entry) == 3, entry
print(entry[2].replace("$$", "$"))
PY
run_guard() { # [name of the command whose rules fail]
  : > "$work/guard.log"
  # shellcheck disable=SC2031 # the outer PATH is the one wanted
  env PATH="$gbin:$PATH" GLOG="$work/guard.log" GFAIL="${1:-}" sh -euc "$(cat "$work/guard.sh")" > /dev/null 2>&1
}
families=(iptables)
if [[ -e /proc/net/if_inet6 ]]; then families+=(ip6tables); fi
want=
for f in "${families[@]}"; do
  want+="$f -A INPUT -p tcp --dport 2375 -i lo -j ACCEPT"$'\n'
  want+="$f -A INPUT -p tcp --dport 2375 -i eth0 -j ACCEPT"$'\n'
  want+="$f -A INPUT -p tcp --dport 2375 -j DROP"$'\n'
done
run_guard || fail "the entrypoint failed"
[[ $(cat "$work/guard.log") == "${want}dockerd " ]] || fail "unexpected sequence: $(cat "$work/guard.log")"
for f in "${families[@]}"; do
  if run_guard "$f"; then fail "the entrypoint went on after $f failed"; fi
  if grep -q '^dockerd' "$work/guard.log"; then fail "the daemon started after $f failed"; fi
done
pass

tname="dind-setup is ready only when a station cannot reach the daemon"
sbin="$work/sbin"
mkdir -p "$sbin" "$work/sroot/scripts"
# Fakes for a whole dind-setup.sh run. The probe container exits PROBE_EXIT.
cat > "$sbin/docker" << 'FAKE'
#!/usr/bin/env bash
echo "docker $*" >> "$SLOG"
case "$*" in
  "network inspect --format "*) echo "$PROBE_GATEWAY" ;;
  "run --rm --network factory-egress "*)
    printf '%s' "${PROBE_CONNECT-0.000000}"
    exit "$PROBE_EXIT"
    ;;
  "ps -aq "*) printf '%s' "${PROXY_LEFT-}" ;;
esac
FAKE
for f in mkdir chown rm; do printf '#!/usr/bin/env bash\nexit 0\n' > "$sbin/$f"; done
# shellcheck disable=SC2016 # expanded by the fake
printf '#!/usr/bin/env bash\necho "touch $*" >> "$SLOG"\n' > "$sbin/touch"
printf '#!/usr/bin/env bash\nexit 0\n' > "$sbin/sleep"
chmod +x "$sbin"/*
cat > "$work/sroot/scripts/build-station-image.sh" << FAKE
[[ \${1:-} != --print ]] || exec bash "$build_script" "\$@"
FAKE
run_setup() { # probe exit code, gateway
  : > "$work/setup.log"
  # shellcheck disable=SC2031 # the outer PATH is the one wanted
  env -u FACTORY_EGRESS_ALLOW_EXTRA PATH="$sbin:$PATH" SLOG="$work/setup.log" PROBE_EXIT="$1" PROBE_GATEWAY="$2" \
    DOCKER_HOST=tcp://fake:2375 FACTORY_REPO_ROOT="$work/sroot" bash "$wdir/dind-setup.sh" > "$work/setup.out" 2>&1
}
for code in 7 28; do
  run_setup "$code" 172.30.0.1 || fail "not ready although the probe could not connect (curl exit $code): $(cat "$work/setup.out")"
  grep -qx 'touch /tmp/dind-setup.ready' "$work/setup.log" || fail "not marked ready (curl exit $code)"
  grep -q '^docker run -d --name factory-egress-proxy' "$work/setup.log" || fail "the proxy was not started"
done
grep -F -- "--entrypoint curl localhost/factory-station:claude-${ver}-opencode-${oc_ver}-gh-${gh_ver} " "$work/setup.log" |
  grep -F -- "--noproxy * " | grep -qF 'http://172.30.0.1:2375/_ping' || fail "wrong probe: $(cat "$work/setup.log")"
# 0: the daemon answered. 52: it connected. 125, 127: the probe did not run.
for args in "0 172.30.0.1" "52 172.30.0.1" "125 172.30.0.1" "127 172.30.0.1" "7 "; do
  if run_setup "${args%% *}" "${args#* }"; then fail "went on with probe exit and gateway '$args'"; fi
  if grep -q '^touch' "$work/setup.log"; then fail "marked ready with probe exit and gateway '$args'"; fi
  if grep -q '^docker run -d' "$work/setup.log"; then fail "started the proxy with probe exit and gateway '$args'"; fi
  grep -qx 'docker rm -f factory-egress-proxy' "$work/setup.log" || fail "an old proxy is left running with '$args'"
  if grep -q 'could not confirm' "$work/setup.out"; then fail "warned although the proxy is gone"; fi
done
# 28 with a connect time: connected, then the answer timed out.
if PROBE_CONNECT=0.000212 run_setup 28 172.30.0.1; then fail "went on although the probe connected before timing out"; fi
if grep -q '^touch' "$work/setup.log"; then fail "marked ready although the probe connected before timing out"; fi
grep -q 'can reach the Docker daemon' "$work/setup.out" || fail "the reason is not logged: $(cat "$work/setup.out")"
if PROXY_LEFT=abc123 run_setup 0 172.30.0.1; then fail "went on with a reachable daemon"; fi
grep -q 'could not confirm the egress proxy is gone' "$work/setup.out" || fail "a proxy that was not removed is not reported"
pass

# --- live: the proxy checks of station-container.md section 3 ---------------
tname="proxy checks from inside the sidecar"
if [[ ${FACTORY_TEST_LIVE:-} != 1 ]]; then
  skip "set FACTORY_TEST_LIVE=1 with the project up"
else
  station_img="localhost/factory-station:claude-${ver}-opencode-${oc_ver}-gh-${gh_ver}"
  # inner HOST [docker run options]: prints the HTTP status curl got ("000" on failure).
  inner() {
    local host=$1
    shift
    docker compose -f "$compose" exec -T dind-setup docker run --rm --network factory-egress "$@" \
      "$station_img" curl -sS -o /dev/null -m 15 -w '%{http_code}' "https://$host/" 2> /dev/null || true
  }
  proxy=(-e HTTPS_PROXY=http://factory-egress-proxy:8888)
  [[ $(inner api.github.com "${proxy[@]}") == 200 ]] || fail "api.github.com not reachable through the proxy"
  [[ $(inner example.com "${proxy[@]}") == 000 ]] || fail "example.com reachable through the proxy"
  [[ $(inner api.github.com) == 000 ]] || fail "api.github.com reachable without the proxy"
  pass

  tname="no container in the sidecar can reach its daemon"
  # The lanes and dind-setup reach it over the Compose network; bridges cannot.
  for svc in watcher-main watcher-build dind-setup; do
    docker compose -f "$compose" exec -T "$svc" docker version > /dev/null || fail "$svc cannot reach the daemon"
  done
  eth0=$(docker compose -f "$compose" exec -T dind sh -c "ip -4 -o addr show dev eth0 | awk '{sub(/\\/.*/, \"\", \$4); print \$4}'")
  [[ -n $eth0 ]] || fail "the sidecar has no eth0 address"
  for net in factory-egress factory-egress-out bridge; do
    gw=$(docker compose -f "$compose" exec -T dind docker network inspect --format '{{(index .IPAM.Config 0).Gateway}}' "$net")
    [[ -n $gw ]] || fail "$net has no gateway address"
    for addr in "$gw" "$eth0"; do
      code=0
      connected=$(docker compose -f "$compose" exec -T watcher-main docker run --rm --network "$net" --entrypoint curl "$station_img" \
        -s -o /dev/null -w '%{time_connect}' --noproxy '*' --connect-timeout 5 -m 10 "http://$addr:2375/_ping") || code=$?
      [[ $code:$connected == 7:0.000000 || $code:$connected == 28:0.000000 ]] ||
        fail "$net to $addr:2375: curl exit $code, connect time $connected, wanted 7 or 28 and no connection"
    done
  done
  pass
fi
echo "all watcher compose tests passed"
