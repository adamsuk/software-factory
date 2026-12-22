# Compose watcher: both lanes in Docker

One Docker Compose project, `containers/watcher/compose.yaml`, runs the whole
watcher on any Docker host and keeps it running (#569). It replaces the
hand-prepared host of `docs/runbooks/local-watcher.md` and the Quadlet steps of
`docs/runbooks/station-container.md`.

| Service | What it is |
| --- | --- |
| `watcher-main`, `watcher-build` | The same image and `scripts/watcher/watch.sh`, with `LANE=main` and `LANE=build`. |
| `dind` | A privileged Docker-in-Docker sidecar. Station and work-order containers run in it, never on the host's Docker daemon. The host socket is not mounted anywhere. |
| `dind-setup` | Builds the station and proxy images inside the sidecar, creates the internal network `factory-egress`, and runs the egress proxy (`containers/egress-proxy`) on it and on `factory-egress-out`. Not ready if a station could reach the sidecar's Docker daemon (section 4). Stations in the sidecar have no way out except the proxy and its `allowlist.txt`. |

Every service has `restart: unless-stopped`, so all come back after a crash or
a reboot. State lives in named volumes: `factory-home` (`FACTORY_HOME`: watch
root, ledger, budget), `factory-work` (clones and temp files) and `dind-data`
(the sidecar's images). A restart or an image rebuild keeps them.

## 1. Install on a fresh host

You need Docker with the compose plugin, and a clone of this repository.

```bash
cd containers/watcher && cp .env.example .env
```

Fill in `.env` (section 2), put the App's private key on the host, then:

```bash
docker compose -f containers/watcher/compose.yaml up -d --build
```

The first start builds the watcher image, then the sidecar builds the station
and proxy images, which takes a few minutes. Both lanes start once `dind-setup`
is healthy.

The images are linux/amd64: the station and watcher images download the amd64
`gh` build. An arm64 host is not supported yet.

## 2. Where each secret goes

| Secret | Where |
| --- | --- |
| `FACTORY_GH_APP_ID`, `FACTORY_GH_APP_INSTALLATION_ID` | `containers/watcher/.env` |
| The App's private key | A file on the host, outside the repository, mode 0600. Put its path in `FACTORY_GH_APP_KEY_HOST_FILE`; compose mounts it read-only at `/run/secrets/gh-app-key.pem`, and `FACTORY_GH_APP_KEY_FILE` points there inside the containers. |
| `XAI_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, and the other provider credentials | `containers/watcher/.env`, only the ones your provider needs (`docs/runbooks/local-watcher.md`). Builds follow `FACTORY_PROVIDER` too, so with `claudecode` or `opencode` no Grok credential is needed |
| Repos and approver | `FACTORY_HOME_REPO`, `FACTORY_REPOS`, `FACTORY_APPROVER_LOGIN`, `FACTORY_BLOCKED_OWNERS` in `.env` |

**Working hours.** `FACTORY_WATCH_HOURS` in `.env` sets the Europe/London
window both lanes (and the board-sync and autopush loops) work in, as `HH-HH`:
start hour inclusive, end hour exclusive, `24` allowed as the end, for example
`08-22`. Unset or empty is `07-24`. A window that wraps past midnight is not
supported. An invalid value (bad format, an hour above 24, a start not before
the end) fails the preflight, which names the variable, so the entrypoint
exits 66; it never falls back to a wider window. Changing the value needs
`docker compose up -d` (it is read from the environment); the first release
that reads it also needs a rebuild (`docker compose build`, then `up -d`).

`.env` and `*.pem` are git-ignored. `.env.example` lists every name with no
value. The image holds no credential, and no `~/.config/gh` or personal token
is mounted or read.

**Bot only.** The entrypoint mints an installation token with
`scripts/gh-app-token.sh` and refuses to start (exit 64 for a missing setting,
65 when it does not get a `ghs_` token) so the factory never writes as a
person. It then runs `scripts/watcher-preflight.sh` (exit 66 on failure) and
starts the lane. A watcher stuck restarting with one of those codes is a
configuration problem: read the log line.

**Git pushes.** `gh` reads `GH_TOKEN`, plain `git` does not. The entrypoint
therefore sets a git credential helper for `https://github.com` that runs
`gh auth git-credential`, which hands git the current `GH_TOKEN` (the bot's
installation token, refreshed by `run-work-order.sh` and `watch.sh` before they
push). It is set through `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_n` /
`GIT_CONFIG_VALUE_n` in the environment, appended after any `GIT_CONFIG_*`
entries you set yourself, so no `.gitconfig`, remote URL or file holds a token.
Check with `docker compose exec watcher-build git config --get-all credential.https://github.com.helper`
(expect `!gh auth git-credential`). A change to the entrypoint needs
`docker compose up -d --build`.

## 3. Start, stop, logs

```bash
docker compose -f containers/watcher/compose.yaml up -d
```

```bash
docker compose -f containers/watcher/compose.yaml stop
```

```bash
docker compose -f containers/watcher/compose.yaml logs -f watcher-main watcher-build
```

`down` removes the containers and keeps the volumes. `down -v` also deletes the
state and the ledger: do not.

## 4. Check the proxy

With the project up, `FACTORY_TEST_LIVE=1 scripts/test-watcher-compose.sh` runs
the three checks of `docs/runbooks/station-container.md` section 3 from inside
the sidecar: `api.github.com` answers 200 through the proxy, `example.com` does
not, and nothing connects without the proxy. It also checks that no container
in the sidecar can reach the sidecar's Docker daemon. Without `FACTORY_TEST_LIVE` the
script runs the checks that need no credentials.

**The sidecar's daemon.** It listens on port 2375 with no authentication, and
whoever reaches it controls every container and shared volume in the sidecar.
The `dind` entrypoint in `compose.yaml` therefore adds firewall rules (IPv4 and
IPv6) before the daemon starts: the port answers on loopback and on `eth0`, the
Compose network the watchers use, and is dropped on every bridge inside the
sidecar. They are added on every start, and the daemon does not start without
them. Keep `dind` on that one network, and do not override its `entrypoint`.

On every start `dind-setup` tries to reach the daemon from a station container
on `factory-egress`. If it connects, or the check cannot run, `dind-setup`
removes the egress proxy, so stations have no way out, logs why (and says so if
it could not confirm the removal) and exits without becoming healthy. Read the
reason with:

```bash
docker compose -f containers/watcher/compose.yaml logs dind-setup
```

The first `up -d` with this change recreates `dind`, which stops any station
that is running: do it when both lanes are idle.

## 5. Upgrade the image

Pull the new code, then rebuild and recreate:

```bash
git pull && docker compose -f containers/watcher/compose.yaml up -d --build
```

The watcher image carries a copy of `scripts/`, so the running watcher changes
only on a rebuild. A change to the station or proxy pins is picked up by
`dind-setup`, which rebuilds those images in the sidecar on every start. Pins
for the base image, `gh` and the station tag are in
`scripts/build-station-image.sh`; `scripts/test-watcher-compose.sh` fails when
the watcher image's pins drift from them.

`DIND_IMAGE` defaults to `docker:27-dind` pinned by digest (see
`containers/watcher/compose.yaml`); override it in `.env` only to move the pin.

The watcher image needs `docker-buildx` because the proxy image build uses
BuildKit-only syntax (`COPY --chmod`).

## 6. Run exactly one copy, across all hosts

Run the project on **one host only**. Two hosts running the watcher at once
would work the same issues twice: the lock that keeps the lanes apart is a file
in the state volume, so it does not stretch across hosts. Before starting here,
stop the project (or the hand-started lanes of `local-watcher.md`) everywhere
else. When moving hosts, stop the old one first. A lock shared across hosts is
not built; the webhook and job queue (#531) is the lasting fix.
