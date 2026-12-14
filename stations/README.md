# Stations

Stations are provider-agnostic implementations of factory roles. The canonical definitions live in `agents/roles/*.md` and are composed with `AGENTS.md` by `scripts/station-run.sh`.

## Architecture

1. **Canonical prompts** (`AGENTS.md`, `agents/roles/*.md`) - Provider-agnostic rules and role definitions
2. **Station runner** (`scripts/station-run.sh`) - Composes prompts and delegates to adapters
3. **Adapters** (`adapters/*/`) - Translate to provider-specific CLIs/APIs
4. **Orchestration** (`scripts/foreman-orchestrate.sh`) - Starts a station. It does not pick an issue or merge.
5. **GitHub trail** (`scripts/station-post.sh`, `stations/github-writes.md`) - The comment and the single `factory:*` label a person sees on the issue. Every provider uses it. The Grok watcher keeps its own poster.

## Which providers can run which roles

Every adapter takes the same composed bundle, but the `builder` role is not one
thing across providers, and treating it as one has cost two wrong conclusions
(#154, #158).

| Provider | Non-builder roles | `builder` | What the builder actually does |
| --- | --- | --- | --- |
| `grok` | yes | yes | `adapters/grok/run.sh` execs `scripts/run-work-order.sh`: clones to the bench root, runs `setup_command` and `test_command`, squash-commits, pushes, opens the pull request and sets `factory:gate` |
| `opencode` | yes | yes | runs the prompt in the working tree, or, when the work order's `repo:` names another repo, in a writable clone of it (#171). No test run, no test run, no commit, no pull request, no label |
| `claudecode` | yes | yes (since #158) | as `opencode`, including the cross-repo clone. Uses `${FACTORY_MODEL:-sonnet}` when the CLI supports `--model`, else the CLI's own default; the adapter probes rather than requiring it. Builder included either way |

So "the bench ran" means two different things. On `grok` it means the full
station. On `opencode` and `claudecode` it means the edits exist in the tree and
every step after the build is still owed. Do not report a station as complete on
the strength of a provider that cannot complete it.

The grok builder clones into the bench root — `$FACTORY_WORKSPACE` (default
`FACTORY_WORKSPACE=/workspace`), with a loud fallback when that is unusable
(#154). The other two
work in a fresh clone of the target repo, cut from its default branch, with a
real push URL (`/tmp/station-xr-*`, `GH_REPO` set when the work order names
another repo). That holds for the foreman too, and for a same-repo builder: no
writable station ever works in, or gets a read-write mount of, the operator's
live checkout (#573, AGENTS.md section 7). `station-run.sh` leaves the clone in
place and prints `station-run: writable-clone-path <path>` on stdout, so
whoever reads that line owns the clone, commits and pushes from it (the
foreman's work order included) and removes it. They still leave edits only: no
commit, push or pull request.
For reading roles, `scripts/station-run.sh`'s read-only/writable
decision is the only thing standing between a reading role and the real repo.

Until #158, `claudecode` refused `builder` outright, on the stated grounds that
builder requires `run-work-order.sh`. That was false — `run-work-order.sh` is
reached only from the grok adapter — and it meant the one role that writes code
had a single provider with no fallback.

## Which roles may write

A station that reads must not be able to write. On 2026-10-28 the reviewer
station edited five files and staged them, including an existing test
assertion, because its brief said "post only through `scripts/station-post.sh`"
and nothing enforced it (#142).

| Role | Changes the repo? | How |
| --- | --- | --- |
| `intake` | no | `--read-only` |
| `research` | no | `--read-only` |
| `reviewer` | no | `--read-only`, set by `foreman-orchestrate.sh review` |
| `monitor` | no | `--read-only`; its scripts are read-only already |
| `auditor` | no | `--read-only`; prints the audit and the `Line audit` workflow records it |
| `foreman` | **yes** | writes the work order to `agents/work-orders/` (`agents/roles/foreman.md` step 3), so it runs in a fresh clone of the repo and commits and pushes the work order from there (#573) |
| `builder` | **yes** | changes the files a work order asks for; `--read-only` is refused for it. `scripts/run-work-order.sh --push` also requires the issue to be on `factory:building` (run `station-post.sh pickup` first) and exits 8 before `git push` otherwise (#563) |

`scripts/station-run.sh` runs the reading roles — `intake`, `research`,
`reviewer`, `monitor`, `auditor` — in a throwaway `git clone` under `/tmp`, and deletes it
afterwards. That is the default, not an opt-in: `--writable` is the deliberate
way out. Only committed state is copied, so a station sees the head commit, not
the caller's uncommitted changes.

The clone keeps `origin`'s fetch URL and has its **push** URL broken. Keeping
the fetch URL is deliberate: removing the remote blinded the reviewer, because
`gh` infers the repository from it, so inside the sandbox it could not read the
pull request, its checks, or CodeRabbit's comments — the things §10.4 asks it to
review against. It reviewed the local diff instead and said so (#149).

A station given `--repo` also gets `GH_REPO` set to it, so an unqualified `gh`
read inside the sandbox cannot fall back to this checkout's `origin` and inspect
the wrong repository.

A global `remote.origin.pushurl` would survive into the clone alongside the
blocked one — `pushurl` is multi-valued, so git would push to both. The station
checks the effective push URLs after setting the blocked one and refuses to run
if any other remains, naming it.

**What this does and does not stop.** On its own the clone only moves the
working directory and breaks the push URL: an agent writing relative paths has
its edits thrown away and a plain `git push` fails. It does not deny access to
the original checkout by absolute path. CodeRabbit raised that on PR #143 and it
was right.

The boundary is the station container (#418, #424). `station-run.sh` starts
every adapter in a fresh container on a restricted network, and for a read-only
station it mounts only the throwaway clone, the start-of-run snapshot of the
scripts and the prompt bundle. The original checkout, this host's home
directory, its `gh` login and every other repository on the box are not in the
container, so an absolute path has nothing to reach. With no image, no
restricted network or no provider credential, `station-run.sh` exits 9 and
starts nothing; each adapter also refuses to start its CLI outside the
container. Host setup is in `docs/runbooks/station-container.md`.

One thing is still outside it. The Grok builder goes to
`scripts/run-work-order.sh`, which clones, runs the target repo's tests and
pushes on the host, and puts only the model child in a container. That stays
as it is for now: the script, not the model, does the clone and the push, but
the tests it runs are code the model just wrote. The watcher's own Grok calls
(`scripts/watcher/watch.sh`) run in the container since #428.

There is one deliberate exception for the watcher. A watcher host that is
itself a disposable sandbox and cannot run a container may set
`FACTORY_GROK_ON_HOST=host-is-a-disposable-sandbox` (#440). The watcher then
starts `grok` on that host, logs every such run as uncontained, and keeps the
host's `gh` login, the App settings and the secrets directory out of grok's
reach as far as environment and deny rules can. That is weaker than the
container; `docs/runbooks/station-container.md` says what it does not protect.
Stations do not honour the setting.

A clone and not a linked worktree on purpose: a worktree shares `.git/config`
with the real repository, so removing the worktree's `origin` removes the
repository's own remote. That happened while building #142.

CodeRabbit is held off by `.coderabbit.yaml`, which disables `autofix`,
`fix_ci`, `unit_tests` and `docstrings`. Its **autopilot** is not covered: that
feature has no key in CodeRabbit's config schema, and its Autofix checkbox
still appeared on PR #143 after CodeRabbit had read the new config. Turning it
off is a dashboard setting (#142).

This is the filesystem and network half only. The station still holds a GitHub
token (`GH_TOKEN`, forwarded into the container by name), so it could still
write through the API: comment, label, or merge where the ruleset allows.
`station-run.sh` mints an installation token when the App is configured, which
is short-lived but not scoped per run. Closing that needs a per-run scoped
token (#7, #213). Until then the API side rests on the brief and the ruleset.

## 05 Review waits for the review bot first

`foreman-orchestrate.sh review` runs `scripts/wait-for-review-bot.sh` before the
reviewer role, because §10.4 has the independent review weigh CodeRabbit's
comments and it cannot do that if CodeRabbit has not finished.

It had not been waiting. Across #141, #143 and #146 CodeRabbit left **16 inline
findings** and no verdict read any of them; four were real, and one had broken
the pull request it was reviewing.

The wait is satisfied when the bot has posted a review **or** a review comment
written against that exact commit. Both are checked, because neither is
sufficient alone — on #149 CodeRabbit left a review record on `79632eb` with no
comments.

The two use different fields, which matters. GitHub **re-anchors** a review
comment when the diff moves under it, rewriting `commit_id` to a newer commit
while `original_commit_id` keeps the one it was written against. Every comment
on #149 reporting `commit_id` `a8ca777` had originated on an older head, and
`/reviews` had no record for `a8ca777` at all — so matching `commit_id` ended
the wait on a head the bot had never seen, the exact failure this exists to
prevent. Comments are matched on `original_commit_id`; reviews on `commit_id`.

The bot's check is only a secondary signal, and only when the requested commit
is the pull request's current head: `gh pr checks` always reports the head, so a
terminal check says nothing about an older commit. The check alone is a poor
proxy anyway — CodeRabbit sits `pending` for many minutes while already posting
findings, and auto-pauses to `skipping` after enough commits, which never
becomes terminal.

A timeout is not fatal. The review still runs, and the reviewer says what it
could and could not see. After §10.2's threshold the wait posts
`@coderabbitai full review` once per head, never twice.

`agents.review_bot: none` skips the wait entirely. A missing `factory.yml` is an
error rather than a silent skip — defaulting to `none` there once made the script
look like it was waiting while doing nothing.

## Self-edits during a run

bash reads a script incrementally. A builder that rewrites `station-run.sh` or
an adapter while it executes makes the live process resume at a stale byte
offset and run a fragment as a command (seen building #171 and #136, exit 0
with the error only on stderr). So `station-run.sh` first copies `scripts/`,
`adapters/`, `AGENTS.md`, `agents/roles/` and `stations/github-writes.md` to
`/tmp/station-snap-*` and re-execs from the copy; git and the work tree still
point at the real checkout. At exit it compares the real files with the
snapshot and prints a notice if they changed, then removes the snapshot.
Factory scripts can therefore be changed by the ticket that runs them.

## Station 06 Artifact

[`docs/stations/06-artifact.md`](../docs/stations/06-artifact.md) is the written
contract for the artifact station: owner, input, output, definition of done and
which enrolled repos meet it today.

## Promoting a release

Stations read `AGENTS.md`, `agents/roles/<role>.md` and
`stations/github-writes.md` from a promoted tag, not from the live tree, so a
merge to `main` does not change agent behaviour until a person promotes it.
`scripts/station-run.sh` and the monitor role resolve the ref as
`FACTORY_RELEASE_REF` if set, else the latest tag matching `v*` (today
`v0.1.0`). With no tag at all it falls back to the working tree.

To promote: review what changed since the current tag
(`git log --oneline v0.1.0..origin/main`), then tag the reviewed commit with the
next version and push it (`git tag v0.2.0 <sha> && git push origin v0.2.0`).
To roll back, point `FACTORY_RELEASE_REF` at the earlier tag, or delete the
newer tag (`git push origin :refs/tags/v0.2.0`). To try an unpromoted change,
set `FACTORY_RELEASE_REF` to a branch or sha for one run.

## Bench clone location

Station 03 Bench (`scripts/run-work-order.sh`) clones the target repo into a
bench workspace, `$FACTORY_WORKSPACE`. Its default is
`FACTORY_WORKSPACE=/workspace` (the documented setup); set it to choose a
different root. If the root does not exist it
will be created if possible; if it cannot be created or is not writable the
script falls back to a temporary directory and prints which root it fell back
from and which it is using on stderr (the paths in the run log must match).
If neither the root nor a temporary directory is usable, the script exits with
code 8 naming the root.

To move the bench clone, export `FACTORY_WORKSPACE=/path/with/write/access`
before running the bench (or ensure the default `$FACTORY_WORKSPACE` root
exists and is writable).

## Design Principles

- **Capability-based**: Roles describe what needs to be done, not how (no provider-specific tool calls)
- **Script-first for heavy operations**: Use existing `scripts/run-work-order.sh`, `scripts/gate-issue.sh` rather than reimplementing
- **Untrusted input**: All external content treated as data per AGENTS.md §1
- **Label-driven state machine**: GitHub labels are source of truth (AGENTS.md §9)
- **Provider swappable**: Change `FACTORY_PROVIDER` or adapter without modifying roles

## Usage

```bash
# Run a station directly
FACTORY_PROVIDER=opencode ./scripts/station-run.sh intake issue-context.md

# Dry run to inspect composed prompt
./scripts/station-run.sh --dry-run builder work-order-context.md

# Orchestrated flow. Options may come before or after the action.
./scripts/foreman-orchestrate.sh pick --provider opencode
```

What you see on the issue is whatever `scripts/station-post.sh` posted.
A run that only talks in its own transcript is not a finished station.

## Driving one ticket end to end

[`run-factory.md`](run-factory.md) is the operational playbook for taking a
single backlog ticket through intake → foreman pick/build → gate → review:
which script to run at each step, how to read each one's output, where a
person has to decide instead of an agent, and the gotchas picked up the hard
way ([`run-factory-quirks.md`](run-factory-quirks.md)). It's provider- and
tool-agnostic — follow it whether you're `grok`, `opencode`, `claudecode`,
or a person running the commands by hand.
