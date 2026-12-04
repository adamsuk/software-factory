#!/usr/bin/env bash
# One-time (and every restart) setup of the Docker-in-Docker sidecar (#569).
# Builds the station and proxy images inside the sidecar, creates the two
# networks of docs/runbooks/station-container.md section 2 there, and runs the
# egress proxy on both. Station containers started by the watchers then sit on
# factory-egress, which is internal: the proxy is their only way out.
# Idempotent. Marks itself ready with /tmp/dind-setup.ready for the healthcheck.
set -euo pipefail

root=${FACTORY_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}
export FACTORY_CONTAINER_RUNTIME=docker
: "${DOCKER_HOST:?DOCKER_HOST must point at the dind sidecar}"

rm -f /tmp/dind-setup.ready

# The shared volumes are root-owned on first use; the watcher user writes them.
for dir in /srv/factory/home /srv/factory/work /srv/factory/work/clones /srv/factory/work/tmp; do
  mkdir -p "$dir"
  chown factory:factory "$dir" 2> /dev/null || true
done

bash "$root/scripts/build-station-image.sh"

docker network inspect factory-egress > /dev/null 2>&1 || docker network create --internal factory-egress
docker network inspect factory-egress-out > /dev/null 2>&1 || docker network create factory-egress-out

docker rm -f factory-egress-proxy > /dev/null 2>&1 || true
docker run -d --name factory-egress-proxy --restart unless-stopped \
  --network factory-egress-out localhost/factory-egress-proxy:1 > /dev/null
docker network connect factory-egress factory-egress-proxy

echo "dind-setup: ready"
touch /tmp/dind-setup.ready
exec sleep infinity
