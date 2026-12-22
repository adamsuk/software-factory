#!/usr/bin/env bash
# One-time (and every restart) setup of the Docker-in-Docker sidecar (#569).
# Builds the station and proxy images inside the sidecar, creates the two
# networks of docs/runbooks/station-container.md section 2 there, and runs the
# egress proxy on both. Station containers started by the watchers then sit on
# factory-egress, which is internal: the proxy is their only way out.
# Before that it checks that a container on factory-egress cannot reach the
# sidecar's daemon, and stops, not ready and with no proxy, when one can.
# Idempotent. Marks itself ready with /tmp/dind-setup.ready for the healthcheck.
set -euo pipefail

root=${FACTORY_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}
export FACTORY_CONTAINER_RUNTIME=docker
: "${DOCKER_HOST:?DOCKER_HOST must point at the dind sidecar}"

# Start the egress proxy. FACTORY_EGRESS_ALLOW_EXTRA is a space-separated list
# of extra allowlist entries (EREs, like containers/egress-proxy/allowlist.txt)
# for this host only, such as a LAN Ollama server (#596). Empty or unset: the
# proxy runs the image as built. Otherwise the image's allowlist plus the extras
# is copied into the stopped container before it starts.
start_proxy() {
  docker rm -f factory-egress-proxy > /dev/null 2>&1 || true
  if [[ -z ${FACTORY_EGRESS_ALLOW_EXTRA:-} ]]; then
    docker run -d --name factory-egress-proxy --restart unless-stopped \
      --network factory-egress-out localhost/factory-egress-proxy:1 > /dev/null
  else
    local list entry
    local -a extras
    # Split on whitespace into an array: no pathname expansion, so an ERE such
    # as [ac]* is written as given, not matched against file names.
    read -r -a extras <<< "$FACTORY_EGRESS_ALLOW_EXTRA"
    list=$(mktemp)
    cat "$root/containers/egress-proxy/allowlist.txt" > "$list"
    [[ -z $(tail -c1 "$list") ]] || echo >> "$list"
    for entry in "${extras[@]}"; do
      printf '%s\n' "$entry" >> "$list"
    done
    chmod 644 "$list" # the proxy runs as an unprivileged user
    docker create --name factory-egress-proxy --restart unless-stopped \
      --network factory-egress-out localhost/factory-egress-proxy:1 > /dev/null
    docker cp "$list" factory-egress-proxy:/etc/tinyproxy/allowlist.txt
    rm -f "$list"
    docker start factory-egress-proxy > /dev/null
  fi
  docker network connect factory-egress factory-egress-proxy
}

# Succeed only when a station container ($1 is the image) on factory-egress
# cannot connect to the sidecar's daemon, which listens on the network's gateway
# address unless the dind service's firewall rules in compose.yaml block it.
# Only curl's "could not connect" (7) and "timed out" (28) count as blocked, and
# only with a zero connect time: 28 also covers a timeout after connecting. An
# answer, or a probe that could not run, fails.
check_daemon_isolated() {
  local image=$1 gateway connected code=0
  gateway=$(docker network inspect --format '{{(index .IPAM.Config 0).Gateway}}' factory-egress) || gateway=
  if [[ -z $gateway ]]; then
    echo "dind-setup: cannot check daemon isolation: factory-egress has no gateway address" >&2
    return 1
  fi
  connected=$(docker run --rm --network factory-egress --entrypoint curl "$image" \
    -s -o /dev/null -w '%{time_connect}' --noproxy '*' --connect-timeout 5 -m 10 "http://$gateway:2375/_ping") || code=$?
  case $code:$connected in
    7:0.000000 | 28:0.000000) return 0 ;;
    0:* | 28:?*) echo "dind-setup: a container on factory-egress can reach the Docker daemon at $gateway:2375" >&2 ;;
    *) echo "dind-setup: the daemon isolation probe was inconclusive (exit $code)" >&2 ;;
  esac
  return 1
}

# Sourced by scripts/test-watcher-compose.sh for the functions above only.
[[ ${BASH_SOURCE[0]} == "$0" ]] || return 0

rm -f /tmp/dind-setup.ready

# The shared volumes are root-owned on first use; the watcher user writes them.
for dir in /srv/factory/home /srv/factory/work /srv/factory/work/clones /srv/factory/work/tmp; do
  mkdir -p "$dir"
  chown factory:factory "$dir" 2> /dev/null || true
done

bash "$root/scripts/build-station-image.sh"

docker network inspect factory-egress > /dev/null 2>&1 || docker network create --internal factory-egress
docker network inspect factory-egress-out > /dev/null 2>&1 || docker network create factory-egress-out

# Fail closed: without the proxy a station has no way out, so also remove one
# left running by an earlier start.
station_image=$(bash "$root/scripts/build-station-image.sh" --print station | sed -n 's/.* --tag \([^ ]*\) .*/\1/p')
if ! check_daemon_isolated "$station_image"; then
  docker rm -f factory-egress-proxy > /dev/null 2>&1 || true
  if ! left=$(docker ps -aq --filter 'name=^factory-egress-proxy$') || [[ -n $left ]]; then
    echo "dind-setup: could not confirm the egress proxy is gone; running stations may still have egress" >&2
  fi
  exit 1
fi

start_proxy

echo "dind-setup: ready"
touch /tmp/dind-setup.ready
exec sleep infinity
