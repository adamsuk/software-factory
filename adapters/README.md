# Provider Adapters

Adapters translate provider-agnostic station execution into provider-specific invocations.

## Structure

- Each provider gets a directory under `adapters/<provider>/`
- Each adapter must provide `run.sh` (executable) that accepts:
  - `--role <role>` - Station role name
  - `--prompt <path>` - Path to composed prompt bundle (includes AGENTS.md + role + context)
  - `--work-order <path>` - Optional work order path
  - `--issue <n>` - Optional issue number
  - `--repo <owner/repo>` - Optional repo
  - Additional args passed through

## Usage

```bash
# Via station-runner (preferred)
./scripts/station-run.sh --provider opencode foreman /path/to/context
```

An adapter is not run directly. It starts a model CLI with tool approval off, so
it refuses (exit 9) unless `scripts/station-run.sh` started it in the station
container, which is where `FACTORY_STATION_CONTAINER=1` is set. A caller that
cannot go through `station-run.sh` uses `scripts/station-container.sh`, as the
watcher does. The Grok builder is the exception: its adapter hands over to
`scripts/run-work-order.sh`, which starts its own container.

OpenCode attaches the prompt with `opencode run --file`. It does not take
`--prompt-file`. The station prompt includes `stations/github-writes.md`:
comments and `factory:*` labels go through `scripts/station-post.sh`, which
is what shows the run on the issue. The adapter does not merge.

Claude Code takes neither: the bundle goes in on stdin in print mode (`-p`),
and `AGENTS.md` is appended to the system prompt, which is that CLI's
equivalent of grok's `--rules`.

## Probing, not assuming

An adapter asks the CLI what it supports rather than assuming a version.
`opencode run` rejected `--dir` outright in v2.2.0, which stopped every station
on that provider until #140; the adapter now probes for the flag and enters the
repo root itself when it is absent. Fail with a message that says which of the
three things went wrong: the CLI is missing, the CLI lacks a flag the role
needs, or the arguments were wrong. `scripts/test-adapters.sh` covers that
contract for all three providers with fake CLIs on `PATH`.

## Choosing the model

`FACTORY_MODEL` sets which model a station runs on, so the choice lives in the
factory rather than in whatever each CLI happens to default to locally.

| Provider | Default | Notes |
| --- | --- | --- |
| `claudecode` | `sonnet` | `--model` takes an alias (`sonnet`, `opus`, `fable`) or a full name |
| `opencode` | none | Names models `provider/model#variant`, so a bare `sonnet` is invalid there. Passed through only when `FACTORY_MODEL` is set. |
| `grok` | none | Its CLI exposes no model flag, so the variable is ignored |

Deliberately not one value for every provider: the same string is not valid
across these CLIs, and defaulting `opencode` to `sonnet` would break it. Each
adapter probes for `--model` and runs without it rather than failing.

```bash
FACTORY_MODEL=opus ./scripts/station-run.sh --provider claudecode reviewer ctx.md
```

## Local models (Ollama)

`FACTORY_PROVIDER=opencode` can run stations against an Ollama server on the
watcher host's LAN. Three settings, none committed to the repo. For the
Compose watcher, put them in `containers/watcher/.env`: exports in the host
shell do not reach the watcher containers. The watchers read that file
directly; `FACTORY_EGRESS_ALLOW_EXTRA` reaches `dind-setup` by Compose
interpolation from the same file. The `export` lines below are for a watcher
run straight from a shell; `FACTORY_EGRESS_ALLOW_EXTRA` is not one of those
(see the egress note below).

- `OPENCODE_CONFIG_CONTENT`: opencode's inline JSON config. It and
  `FACTORY_MODEL` are forwarded into the station container by name. With it
  set, no API key is needed. Builds use it too: `scripts/run-work-order.sh`
  keeps its `$schema`, `provider`, `model`, `small_model`,
  `enabled_providers` and `disabled_providers` keys, drops the rest, and puts
  the builder's own `permission` and `autoupdate` on top, so it adds the
  provider but cannot loosen the builder's deny rules (#628).
- `FACTORY_MODEL`: `<provider id>/<model>`, e.g. `ollama/qwen3-coder`.
- `FACTORY_EGRESS_ALLOW_EXTRA`: **Compose watcher only.** Space-separated
  EREs appended to the egress proxy's allowlist by
  `containers/watcher/dind-setup.sh`, e.g. `^192\.168\.1\.50$`. Nothing else
  reads it, so exporting it in a shell does not open egress for a
  shell-started watcher. tinyproxy forwards plain HTTP, so a host entry is
  enough for `http://<lan-ip>:11434`.

```bash
export FACTORY_MODEL=ollama/qwen3-coder
export OPENCODE_CONFIG_CONTENT='{
  "$schema": "https://opencode.ai/config.json",
  "provider": {
    "ollama": {
      "npm": "@ai-sdk/openai-compatible",
      "name": "Ollama (LAN)",
      "options": { "baseURL": "http://192.168.1.50:11434/v1" },
      "models": { "qwen3-coder": { "name": "Qwen3 Coder" } }
    }
  }
}'
```

### Allowing the host for a shell-started watcher (Quadlet proxy)

A watcher started from a shell sends station traffic through the Quadlet
proxy (`containers/egress-proxy/factory-egress-proxy.container`), not through
`dind-setup.sh`. Its allowlist is `containers/egress-proxy/allowlist.txt`,
baked into the `localhost/factory-egress-proxy:1` image at build time; the unit
mounts nothing, so editing the file on the host changes nothing until the image
is rebuilt. To allow a LAN Ollama:

1. Add the host as an ERE line to `containers/egress-proxy/allowlist.txt`,
   e.g. `^192\.168\.1\.50$`. Keep this local; don't commit your LAN address.
2. Rebuild the image with `scripts/build-station-image.sh` (same
   `factory-egress-proxy:1` tag).
3. Recreate the proxy so it runs the new image:
   `systemctl --user restart factory-egress-proxy.service`.

The other settings (`FACTORY_MODEL`, `OPENCODE_CONFIG_CONTENT`) stay as
exports in the shell. See `docs/runbooks/station-container.md` for the proxy
setup.

## Role coverage

`builder` runs in `scripts/run-work-order.sh`, which starts the CLI for
`FACTORY_PROVIDER` itself (grok, Claude Code or opencode) rather than through
these adapters. Every other role runs from the composed bundle on any provider.

## Available Adapters

- `opencode/` - OpenCode CLI adapter
- `grok/` - Grok CLI adapter (uses existing `scripts/run-work-order.sh` for builder)
- `claudecode/` - Claude Code adapter (non-builder roles)
- `stub/` - test-only adapter: no model CLI, one fixed output per role (`scripts/test-provider-smoke.sh`)

## Adding a New Provider

1. Create `adapters/<provider>/run.sh`
2. Make it executable
3. Implement the interface above
4. Set `FACTORY_PROVIDER=<provider>` or pass `--provider`
