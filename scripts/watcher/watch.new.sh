#!/usr/bin/env bash
# Build lane (#520): the watcher is one script, watch.sh. This sets LANE=build.
# Run it, or source it as the tests do.
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export LANE=build
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then exec bash "$here/watch.sh" "$@"; fi
# shellcheck source=watch.sh
source "$here/watch.sh"
