#!/usr/bin/env bash
# Watcher container entrypoint (#569): the bot, or nothing.
#
# Mints a GitHub App installation token with scripts/gh-app-token.sh and
# refuses to start unless it gets a ghs_ token. It never runs `gh auth login`
# and never reads a gh config: the image has none, and GH_TOKEN is the only
# GitHub credential. Then runs scripts/watcher-preflight.sh and starts the lane
# (LANE=main or build) with scripts/watcher/watch.sh.
#
# Names only in every message: no token, key or value is printed.
# Exit codes: 0 never (the lane runs until stopped), 64 setting missing,
# 65 token not minted or not a ghs_ token, 66 preflight failed.
set -euo pipefail
set +x

root=${FACTORY_REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}

die() { echo "watcher-entrypoint: $2" >&2; exit "$1"; }

missing=()
for name in FACTORY_GH_APP_ID FACTORY_GH_APP_INSTALLATION_ID FACTORY_GH_APP_KEY_FILE; do
  [[ -n ${!name:-} ]] || missing+=("$name")
done
if [[ ${#missing[@]} -gt 0 ]]; then
  die 64 "refusing to start, the bot is not configured: missing ${missing[*]}"
fi
[[ -f $FACTORY_GH_APP_KEY_FILE && -r $FACTORY_GH_APP_KEY_FILE ]] \
  || die 64 "refusing to start: FACTORY_GH_APP_KEY_FILE is not a readable file"

# A personal login must not leak in, even if the environment carries one.
unset GH_TOKEN GITHUB_TOKEN GH_ENTERPRISE_TOKEN GITHUB_ENTERPRISE_TOKEN GH_CONFIG_DIR

token=$(bash "$root/scripts/gh-app-token.sh" 2> /dev/null) || token=""
[[ $token == ghs_* ]] \
  || die 65 "refusing to start: no GitHub App installation token (ghs_) from FACTORY_GH_APP_ID, FACTORY_GH_APP_INSTALLATION_ID and FACTORY_GH_APP_KEY_FILE"
export GH_TOKEN=$token
unset token

# A git identity for commits in any clone (#581). The image has no .gitconfig,
# so without this a build commits nothing. Same identity watch.sh sets on its
# own clones; an identity the operator already set (environment) wins.
export GIT_AUTHOR_NAME=${GIT_AUTHOR_NAME:-${GIT_COMMITTER_NAME:-factory-watch}}
export GIT_AUTHOR_EMAIL=${GIT_AUTHOR_EMAIL:-${GIT_COMMITTER_EMAIL:-factory-watch@users.noreply.github.com}}
export GIT_COMMITTER_NAME=${GIT_COMMITTER_NAME:-$GIT_AUTHOR_NAME}
export GIT_COMMITTER_EMAIL=${GIT_COMMITTER_EMAIL:-$GIT_AUTHOR_EMAIL}

# git push over HTTPS (#591). `gh` reads GH_TOKEN; plain git does not, and the
# image has no .gitconfig, so every push failed with "could not read Username".
# Give git a credential helper for github.com that defers to
# `gh auth git-credential`, which reads the current GH_TOKEN on each call (the
# build and watch scripts refresh it before they push). Set through
# GIT_CONFIG_* so nothing is written to disk and no token is stored; entries the
# operator already set are kept, ours is appended after them.
git_cfg_n=${GIT_CONFIG_COUNT:-0}
[[ $git_cfg_n =~ ^[0-9]+$ ]] || die 64 "refusing to start: GIT_CONFIG_COUNT is not a number"
export "GIT_CONFIG_KEY_${git_cfg_n}=credential.https://github.com.helper"
export "GIT_CONFIG_VALUE_${git_cfg_n}=!gh auth git-credential"
export GIT_CONFIG_COUNT=$((git_cfg_n + 1))
unset git_cfg_n

LANE=${LANE:-main}
case $LANE in
  main | build) ;;
  *) die 64 "LANE must be main or build" ;;
esac
export LANE

# watcher-preflight.sh wants the state directory to exist; it creates nothing.
FACTORY_HOME=${FACTORY_HOME:-/srv/factory/home}
FACTORY_WATCH_ROOT=${FACTORY_WATCH_ROOT:-$FACTORY_HOME/factory-watch}
export FACTORY_HOME FACTORY_WATCH_ROOT
mkdir -p "$FACTORY_WATCH_ROOT/state"
chmod 0700 "$FACTORY_WATCH_ROOT/state"

bash "$root/scripts/watcher-preflight.sh" || die 66 "refusing to start: watcher-preflight.sh failed"

exec bash "$root/scripts/watcher/watch.sh" "$@"
