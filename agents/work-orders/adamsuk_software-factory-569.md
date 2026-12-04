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
attempt: 2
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

## Fix (attempt 2)

The escalated PR #575 was verified on a Docker host (Docker 29.10, Compose v5.8) on 2026-12-04. Static tests, `docker compose config` and the image credential check pass, but `docker compose up -d dind-setup` never becomes healthy: the watcher image installs Debian's `docker-cli` without the buildx plugin, so `scripts/build-station-image.sh` run inside `dind-setup` falls back to the legacy builder, and the egress-proxy build fails at `COPY --chmod=644 tinyproxy.conf ...` with "the --chmod option requires BuildKit". With `docker-buildx` added, `dind-setup` gets healthy and `FACTORY_TEST_LIVE=1 scripts/test-watcher-compose.sh` passes all three proxy checks.

Change exactly this, on the existing branch, in the PR's own files only:

- [ ] `containers/watcher/Containerfile`: add the Debian package `docker-buildx` to the `apt-get install` list next to `docker-cli`.
- [ ] `scripts/test-watcher-compose.sh`: add `docker-buildx` to the `for tool in ...` list of packages the Containerfile must install, so the test fails without the package.
- [ ] Default `DIND_IMAGE`: pin it by digest as `docker:27-dind@sha256:aa3df78ecf320f5fafdce71c659f1629e96e9de0968305fe1de670e0ca9176ce` (in `containers/watcher/compose.yaml`), and update the runbook text in `docs/runbooks/compose-watcher.md` that says it is an unpinned tag, if there is any.
- [ ] `docs/runbooks/compose-watcher.md`: one sentence noting the watcher image needs `docker-buildx` because the proxy image build uses BuildKit-only syntax.

No other changes. Run `bash scripts/test-watcher-compose.sh` and the repo's test command before handing off.
