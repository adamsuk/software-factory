---
repo: adamsuk/software-factory
issue: 569
issue_repo: adamsuk/software-factory
title: "feat: compose project for the whole watcher (#569)"
branch: factory/569-compose-watcher
base: main
test_command: "bash scripts/test-watcher-compose.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

Run the whole watcher from one Docker Compose project (`containers/watcher/`): `watcher-main` and `watcher-build` from one new watcher image (`scripts/watcher/watch.sh` with `LANE` per service), a privileged `dind` sidecar for station containers (no host socket), the existing egress proxy on an internal network, named volumes for state, and a bot-only entrypoint that refuses to start without a `ghs_` installation token.

## Acceptance criteria

- [ ] `docker compose -f containers/watcher/compose.yaml config` succeeds with only `.env.example` copied to `.env`
- [ ] every service has `restart: unless-stopped`; no service mounts `/var/run/docker.sock`
- [ ] the entrypoint exits non-zero when `FACTORY_GH_APP_ID`, `FACTORY_GH_APP_INSTALLATION_ID` or `FACTORY_GH_APP_KEY_FILE` is unset, and never calls `gh auth login` or reads a host gh config
- [ ] the entrypoint runs `scripts/watcher-preflight.sh` before the lane and exits non-zero when it fails
- [ ] from inside the sidecar, a station container reaches `https://api.github.com/` via the proxy and fails to reach `https://example.com/` and to connect without the proxy (`docs/runbooks/station-container.md` section 3)
- [ ] the watcher image holds no credentials (test inspects its environment and `/root`, `/home`)
- [ ] new `scripts/test-watcher-compose.sh` covers the credential-free checks above and exits zero
- [ ] new `docs/runbooks/compose-watcher.md` covers fresh-host install, where each secret goes, start/stop, logs, image upgrade, and running exactly one copy across all hosts; `docs/runbooks/local-watcher.md` and `scripts/watcher/README.md` link to it
- [ ] the image's base and `gh` are pinned and verified like `scripts/build-station-image.sh`; `.env.example` lists variable names with no values

## Out of scope

Adding the test to CI (`.github/workflows/**` is protected), a cross-host lock (#531), arm64 images.

## Likely files

- `containers/watcher/**`
- `scripts/test-watcher-compose.sh`
- `docs/runbooks/compose-watcher.md`, `docs/runbooks/local-watcher.md`, `scripts/watcher/README.md`
- `CHANGELOG.md`

Reconstructed after the build (the foreman did not commit a work order); PR #575.
