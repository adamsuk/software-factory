# software-factory

An end-to-end software factory: an agent-driven pipeline that triages
incoming issues, builds and tests fixes, reviews them, and ships the
result, built on top of [adamsuk/gh-factory](https://github.com/adamsuk/gh-factory)'s
generic repo baseline. This repo holds the backlog of changes and the
periodic security audits, scored against the
[Line](https://adamsuk.github.io/line/) guide, that drive that work.

The audits are dated records. They set out the security gaps found when
each one ran — for example agents using the owner token, an unprotected
`main`, and no production approval gate. That is historical audit evidence,
not a statement of current security posture: this README does not claim
those gaps have been fixed, and does not claim they remain open. See the
dated audit files for what each one recorded, and the visibility column
below for the repository's current visibility, which this README does not
change.

The audits linked below describe specific operational details — analytics
project ids, GitHub ruleset ids, Cloudflare deployment ids, internal service
names and installation-token mechanics — using generic wording in place of
the original values, generalised after the fact for publication. That
wording records that an identifier existed and roughly what kind, not its
original value, and it is not a claim that any finding below was later
fixed: every date, score, sample count and finding still reads as it did
when the audit ran.

## Long-term aim

- **A generic repo setup:** every enrolled repo, in this account and in other
  enrolled organisations, gets the same baseline (settings, rulesets, labels, starter files) from
  [adamsuk/gh-factory](https://github.com/adamsuk/gh-factory).
- **As much shared automation as possible:** reusable workflows hosted in
  gh-factory, and the Grok Bot agents (Issue Shipper, PR Reviewer, Signal
  Issues, Research Scout) running from reviewable, versioned instructions under
  their own identity.
- **Measured against [Line](https://adamsuk.github.io/line/):** a periodic
  read-only audit scores each Line recommendation, and the gaps become issues
  here.

## How the pieces fit

| Piece | Where | Visibility |
| --- | --- | --- |
| Generic baseline and the `gh factory` CLI | [adamsuk/gh-factory](https://github.com/adamsuk/gh-factory) | public, reusable |
| The guide audits are scored against | [adamsuk/line](https://github.com/adamsuk/line) | public |
| Audits, backlog and decisions | this repo, and your GitHub Project board | **private** |
| Delivery repos | repos in other enrolled organisations | org |
| Viva: research site and personal map | [adamsuk/viva](https://github.com/adamsuk/viva) | public, enrolled 2026-11-23 |
| Viva agent skills (`viva`, `viva-assess`) | [adamsuk/viva-skills](https://github.com/adamsuk/viva-skills) | public, enrolled 2026-11-23 |
| Agents | Grok Bot: Issue Shipper, PR Reviewer, Signal Issues, Research Scout | — |

A backlog issue in this repo names one target repository. Issue Shipper does
not pick issues in other repositories on its own.

## Agents

The factory's agents share one set of rules and one brief per role, kept here
so changes to them are reviewed like code (#17):

- [`AGENTS.md`](AGENTS.md): rules every agent follows, Grok Build included.
- [`agents/roles/`](agents/roles): `foreman` (the Software Factory bot),
  `intake` (Signal Issues), `research` (Research Scout), `builder` (Issue
  Shipper, and Grok Build under the foreman) and `reviewer` (PR Reviewer).
- [`agents/grok-build.md`](agents/grok-build.md) and
  [`scripts/run-work-order.sh`](scripts/run-work-order.sh): how the foreman
  runs Grok Build headless on one work order.

Which roles run in a repo, and whether agents may merge there, is set per repo
in `.github/factory.yml` under `agents:` (merging is off by default).

### Review workflow setup

`scripts/review-issue.sh` requires Bash, Python 3 with venv/pip, PyYAML,
`jq`, and an authenticated GitHub CLI (`gh`) **2.50 or newer**:
`scripts/gate-issue.sh` reads check results with `gh pr checks --json`, which
older builds do not have. Without PyYAML the gate stops and names the missing
module. From this repo's root, prepare
and activate an environment before running the review script:

```bash
python3 -m venv ../software-factory.venv
source ../software-factory.venv/bin/activate
python3 -m pip install -r requirements.txt
scripts/review-issue.sh /path/to/work-order.md
```

Use the same activated environment for `bash scripts/test-review-issue.sh`;
the tests use a fake `gh` and do not contact GitHub. The work-order runner's
automatic Python setup also installs `requirements.txt` into its virtual
environment. Shell lint requires `shellcheck` **0.11.0**, the version CI pins in
`.github/workflows/lint.yml` (`shellcheck scripts/*.sh adapters/*/run.sh`).
Install it from the [official release](https://github.com/koalaman/shellcheck/releases/tag/v0.11.0)
(or `brew install shellcheck` if it gives 0.11.0) and check `shellcheck --version`.

## Environment

The scripts and the watcher read their machine paths and owner settings from
these variables, so they run on any machine and for any owner. Unset means the
default below.

| Variable | Default | Used for |
| --- | --- | --- |
| `FACTORY_HOME` | `${XDG_DATA_HOME:-$HOME/.local/share}/software-factory` | base directory every path below derives from |
| `FACTORY_WATCH_ROOT` | `$FACTORY_HOME/factory-watch` | watcher root: logs, `state/`, orders |
| `FACTORY_BUDGET_FILE` | `$FACTORY_HOME/factory-budget.json` | watcher budget |
| `FACTORY_LEDGER_FILE` | `$FACTORY_HOME/factory-ledger.csv` | run ledger |
| `FACTORY_CLONE_ROOT` | `$FACTORY_HOME` | parent of the `wo-*` build clones |
| `FACTORY_WORKSPACE` | `$FACTORY_HOME` | clone root for `scripts/run-work-order.sh` (falls back to a loud temp dir when unusable) |
| `FACTORY_HOME_REPO` | `$GITHUB_REPOSITORY`, then the `origin` remote of the current checkout, then `gh repo view` | `owner/repo` that holds work orders and epics |
| `FACTORY_REPOS` | `$FACTORY_HOME_REPO` | space-separated `owner/repo` list the watcher works on; default for `pr-status.sh`, `review-bot-metrics.sh --all` and `factory-flagged.sh` |
| `FACTORY_APPROVER_LOGIN` | owner part of `FACTORY_HOME_REPO` | human login whose comments count as approval (`<!-- factory:approve -->`) or factory review |
| `FACTORY_BLOCKED_OWNERS` | empty (none) | space-separated owners the watcher never clones, modifies or merges |
| `FACTORY_SECRETS_DIR` | `$HOME/.factory-secrets` | secrets directory the Claude Code backend is denied (`Read(/<absolute path>/**)`) |
| `FACTORY_BOARD_OWNER` | unset (board sync off) | project board owner |
| `FACTORY_BOARD_NUMBER` | unset (board sync off) | project board number |
| `FACTORY_BOARD_PROJECT_ID` | unset (board sync off) | project node id |
| `FACTORY_BOARD_FIELD_ID` | unset (board sync off) | node id of the `factory status` field |
| `FACTORY_BOARD_OPTIONS` | unset (board sync off) | JSON object: status name to option id |
| `TMPDIR` | `/tmp` | where `scripts/station-run.sh` makes its temp directories |

With any `FACTORY_BOARD_*` variable unset, `board-sync.sh` prints `board sync
not configured` and exits 0. More detail on the watcher's variables is in
[`scripts/watcher/README.md`](scripts/watcher/README.md).

## Audits

- [`audits/2026-10-24.md`](audits/2026-10-24.md): the first Line audit.
- [`audits/2026-10-25.md`](audits/2026-10-25.md): the re-run after gh-factory
  existed. The per-gap backlog (#2 to #40) is based on this one.
- [`audits/2026-10-26.md`](audits/2026-10-26.md): the re-run after the agent
  rules and Grok Build landed. Its gaps are grouped into one ticket per Line
  station (label `station`, #43 to #51).
- [`audits/2026-10-28.md`](audits/2026-10-28.md): the first audit scoped to
  **this repo alone**, against guide v2026-10-27 (27 recommendations: 2 met, 13
  partial, 12 missing). Its gaps are prioritised `P0` to `P3` under one parent,
  #134, that spans all nine stations.

Audits are read-only and never print secret values.

## Dashboard

`python3 -m dashboard serve` runs a read-only factory view at
<http://127.0.0.1:8787/>. It refreshes every 60 seconds and caches GitHub reads
for the same time; add `?refresh=1` to the URL to force a fresh read.
`python3 -m dashboard render --out factory.html` writes the same page as one
file. It needs Python 3.10 or newer and an authenticated `gh`, and nothing
else: no packages to install.

The page has four sections:

- **Your actions**, with links to each item:
  - blocked issues, each linked to the factory's comment saying why;
  - anything labelled `needs-scott`;
  - pull requests with an independent-review `PASS` and green required
    checks on the current head, waiting for your approval;
  - `ESCALATE` verdicts;
  - failing-CI pull requests that are out of fix rounds, or are Dependabot's;
  - protected builds held for the `<!-- factory:approve -->` marker, with a
    button that copies it;
  - `needs-target` issues.
- **Running now**:
  - issues in `factory:building` and `factory:gate`, with time in that state;
  - pull requests whose checks are still running;
  - build processes and build clones on this machine from the last day.
- **Pipeline**: one column per `factory:*` label, with `priority: next` and
  P0–P3 first. Each card shows its pull request's checks and review state.
- **Hygiene**: issues stale for more than 3 days in building, gate or review;
  issues with more than one `factory:*` label; issues with none.

Repositories come from `--repo` (repeatable), then `FACTORY_REPOS`. Without
either, it reads `FACTORY_HOME_REPO` (or this checkout's origin) and the
factory's enrolled repositories (the `DEFAULT_REPOS` list in
`scripts/triage-ask.sh`), plus any other `Target repo:` repositories their open
issues name. It sends one GraphQL query
per repository, never a mutation, and never writes to GitHub. Issue and pull
request text is escaped, and only links to github.com are rendered. Tests:
`python3 -m unittest discover tests`.

To run it in a container instead, use `docker-compose.yml` (image built from
`dashboard/Dockerfile`):

```bash
GH_TOKEN=$(gh auth token) FACTORY_HOME_REPO=owner/repo docker compose up -d --build
```

The token is passed in through the environment, so no gh config is mounted. The
two variables can also go in a git-ignored `.env` file. The port is published
on 127.0.0.1 only. The container is read-only and drops all capabilities. Build
clones are mounted read-only from `FACTORY_WORKSPACE`. The container uses
`pid: host`, so build processes on the host show under "Running now". That lets
it see every host process's command line, though not its environment. Remove
the line to keep the container's own process table.

## Working from the board

Your GitHub Project board is the place to work. To set one up, create a GitHub
Project for the repo owner and point `scripts/watcher/board-sync.sh` at it with
the `FACTORY_BOARD_*` variables (see [Environment](#environment)). That script keeps the board in step with the labels,
one way only: **labels are the source of truth** (AGENTS.md §9), so nothing the
board shows can overwrite them, and nothing can loop.

It runs two passes for two different reasons. Membership has no date window, so
every open issue and pull request reaches the board however long ago it was
touched. The `factory status` mirror keeps a 2-day window, because a label that
has not changed in two days needs no write.

### Flagging work

Add **`priority: next`** to an issue from the board's item pane (show Labels as
a board field). More than one issue may carry it.

It is additive on purpose. §9 allows exactly one `factory:*` label, so flagging
with `factory:ready` would mean displacing an issue's real state — a
`factory:blocked` ticket would stop looking blocked. `priority: next` sits
alongside whatever status the issue already has.

Then ask for the flagged work. Nothing is picked up unattended:

```bash
scripts/factory-flagged.sh
```

That lists the flagged issues in the order to work them — `priority: P0` first,
then P1, P2, P3, unprioritised last, then oldest first. It is read-only and
picks up nothing itself.

The watcher honours the same labels: its triage queue and its `factory:ready`
build pickup go `priority: next` first, then P0 to P3, unprioritised last, then
oldest. The labels only reorder; an issue still has to be `factory:ready`
(and pass focus, budgets and in-flight caps) to be built.

Each flagged issue still goes through the stations
([`stations/README.md`](stations/README.md)), and merging stays with the maintainer
(`agents.merge: false`).

### What the board needs

`gh project` calls need the `project` scope, which a plain `repo` token does not
carry:

```bash
gh auth refresh -s project
```

Without it `board-sync.sh` fails with `missing required scopes [read:project]`.
`scripts/factory-flagged.sh` reads labels, not the board, so it works either way.

`board-sync.sh` also needs **bash 4 or newer** (`declare -A`, `${w^}`). Those
are runtime features, so bash 3.2 parses the file and then fails on it — run it
with the `bash` on your `PATH`, not macOS's `/bin/bash`, which is 3.2.

## Backlog labels

| Label | Meaning |
| --- | --- |
| `best practice` / `cutting edge` | Exactly as Line classifies the recommendation. Never re-graded here. |
| `audit-2026-10-25` | Raised by that audit |
| `audit-2026-10-28` | Raised by that audit |
| `area: repo setup` | Repo settings, rulesets, CODEOWNERS, templates |
| `area: delivery & release` | Environments, releases, Dependabot, provenance |
| `area: agents & automation` | Agent identity, briefs, review, fix loops, evals |
| `area: observability` | Metrics, drift and re-audits |
| `area: gh-factory` | Changes to the gh-factory tool or baseline |
| `quick win` / `big gain` | As the audit lists them under quick wins or biggest gains |
| `decision` | Needs the maintainer's call before anyone acts |
| `station` / `station: NN <name>` | Creates or runs one Line station (01 Backlog to 09 Return) |
| `priority: next` | Flagged for pickup from the board. May be on several issues; work them in `priority: P0`-`P3` order with [`scripts/factory-flagged.sh`](scripts/factory-flagged.sh). Additive, so it never displaces a `factory:*` status. |
| `priority: P0` / `P1` / `P2` / `P3` | Urgent, high, medium, low. Set by an audit; the maintainer re-ranks. |
| `factory:triage`, `factory:ready`, `factory:building`, `factory:gate`, `factory:review`, `factory:merge`, `factory:release`, `factory:done`, `factory:blocked` | Exactly one status label at a time. Who sets each one is in [AGENTS.md section 9 (Status labels)](AGENTS.md#9-status-labels-43). |

Your GitHub Project board tracks the same issues with Type, Area, Effort, Target repo and Audit
date fields.
