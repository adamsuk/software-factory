# Factory watcher

Source for the two factory watcher lanes. The scripts read their machine paths and owner settings from environment variables. Each value below is the committed default, so the scripts run on any machine and for any owner. State files, budget contents, ledger contents, and `webhook.curl` are not committed.

## Environment

| Variable | Committed default |
| --- | --- |
| `FACTORY_HOME` | `${XDG_DATA_HOME:-$HOME/.local/share}/software-factory` |
| `FACTORY_WATCH_ROOT` | `$FACTORY_HOME/factory-watch` |
| `FACTORY_BUDGET_FILE` | `$FACTORY_HOME/factory-budget.json` |
| `FACTORY_LEDGER_FILE` | `$FACTORY_HOME/factory-ledger.csv` |
| `FACTORY_CLONE_ROOT` | `$FACTORY_HOME` |
| `FACTORY_WORKSPACE` | `$FACTORY_HOME` |
| `FACTORY_HOME_REPO` | `$GITHUB_REPOSITORY`, then the `origin` remote of the current checkout, then `gh repo view` |
| `FACTORY_REPOS` | `$FACTORY_HOME_REPO` |
| `FACTORY_APPROVER_LOGIN` | the owner part of `FACTORY_HOME_REPO` |
| `FACTORY_BLOCKED_OWNERS` | empty (no owner blocked) |
| `FACTORY_PROVIDER` | `grok` |
| `FACTORY_WATCH_HOURS` | `07-24` |
| `FACTORY_WATCH_TZ` | `Europe/London` |
| `FACTORY_WATCH_SLEEP` | `180` |
| `LANE` | `main` |

`FACTORY_HOME` is the base every path derives from: set it to a directory D and the watcher uses `D/factory-watch`, `D/factory-budget.json`, `D/factory-ledger.csv`, and clone root `D`. `FACTORY_WATCH_ROOT` is the script root: `cd`, logs, `state/`, orders, `webhook.curl`, heartbeat, status, needs-scott, and `PAUSE`. `FACTORY_BUDGET_FILE` and `FACTORY_LEDGER_FILE` are the budget and ledger paths. `FACTORY_CLONE_ROOT` is the parent of the `wo-<owner>_<repo>-<issue>-*` build clones that `push-protected.sh` pushes.

`FACTORY_HOME_REPO` (`owner/repo`) holds work orders and epics: the watcher clones it, plans its epics, and matches focus and close references against it. The watcher usually runs from `FACTORY_WATCH_ROOT`, which is not a clone, so set `FACTORY_HOME_REPO` on the host. `FACTORY_REPOS` is the space-separated `owner/repo` allowlist the lanes work on. `FACTORY_APPROVER_LOGIN` is the human login whose comments count as approval: `push-protected.sh` accepts its comment containing `<!-- factory:approve -->` (or the legacy chat-approval marker). `FACTORY_BLOCKED_OWNERS` is a space-separated list of owners the watcher never clones, modifies or merges, and the prompts name that list; there is no default list in code. `FACTORY_PROVIDER` is `grok`, `claudecode` or `opencode`; `watch.sh` and `watch.new.sh` stop with exit 2 and a message on any other value. The triage, review, plan, foreman, fix and conflict call sites run the `adapters/<provider>/run.sh` adapter for a non-grok provider. Builds run `scripts/run-work-order.sh`, whose builder is that provider too (`grok`, `claudecode` as Claude Code, or `opencode`). `LANE` stays as it is in the lane scripts. The committed default is `main`.

### Model per job kind and one agent run at a time (#617)

Both are opt-in; with neither set the forwarded model and the run order are as before.

| Variable | Default | Meaning |
| --- | --- | --- |
| `FACTORY_MODEL` | unset | The model every run gets (opencode passes it as `--model`). |
| `FACTORY_MODEL_BUILD`, `_FIX`, `_CONFLICT`, `_REVIEW`, `_TRIAGE`, `_PLAN`, `_FOREMAN` | unset | Overrides for one job kind. `BUILD` is `run-work-order.sh`'s builder; `FOREMAN` writes the work order. Unset or empty falls back to `FACTORY_MODEL`. `BUILD` is exported to `run-work-order.sh`, which forwards it into the builder container and passes it to the opencode or Claude Code builder as `--model`. Grok does not read `FACTORY_MODEL`, so with `FACTORY_PROVIDER=grok` no override has an effect. |
| `FACTORY_SINGLE_AGENT_RUN` | unset (off) | `1` makes both lanes share one `flock` on `state/agent-run.lock`, so only one agent run is live at a time, for example on one small GPU with `OLLAMA_NUM_PARALLEL=1`. |
| `FACTORY_AGENT_LOCK_WAIT` | `300` | Seconds a job waits for that lock. On timeout the job is deferred to the next cycle, not failed. |

The watcher resolves one model per run and forwards it to the station as `FACTORY_MODEL`; the adapters are unchanged. Only runs that go through an adapter (`FACTORY_PROVIDER` other than `grok`) use it. The lock is taken when a job passes its availability check and held until its run ends; a build holds it from the foreman run through `run-work-order.sh`. The ledger row for a run is written before the lock is released. Agent processes do not inherit the lock descriptor, so a background process a build starts cannot keep it. Station containers carry the label `factory.station=1`; with the lock on, a labelled station still running when a lane takes the lock was left by a watcher that died mid-run, and it is stopped first (the job is deferred if it will not stop). `state/` must be the same volume in both lanes, as it is in `containers/watcher/compose.yaml`, which passes all of these through to both lanes.

The shared settings and the `factory_*` helpers are defined once, in `factory-env.sh`. Each watcher script loads it from its own directory with the same short loader between `# >>> factory env` and `# <<< factory env`, and sources nothing else. `factory-env.sh` must therefore sit beside the scripts, in a checkout and in `$FACTORY_WATCH_ROOT` alike: a script that cannot read it stops with exit 1 and a message naming the path. Add a shared setting to `factory-env.sh`, not to the scripts.

The lanes can also run as a Docker Compose project that restarts them: `docs/runbooks/compose-watcher.md`.

`FACTORY_WATCH_HOURS` (`HH-HH`, start inclusive, end exclusive, 24 allowed as the end) and `FACTORY_WATCH_TZ` (a tz database name) set the work window; outside it the watcher only writes status. An invalid hours value is outside (fail closed). `FACTORY_WATCH_SLEEP` is the seconds between cycles; a value that is not a positive whole number falls back to 180. `usage`, the status text and the log lines all print these values.

## Lanes

Both lanes are long-running bash processes. Each cycle ends with a cycle sleep: the default is the 180-second cycle sleep, set by `FACTORY_WATCH_SLEEP`.

- Main lane, `watch.sh`. No `LANE` override (committed default `main`). Lock `watch.lock`. Log `watch.log`.
- Build lane, `watch.sh` with `LANE=build` (`watch.new.sh` is a wrapper that sets it). Lock `watch-build.lock`. Log `watch-build.log`.

`FACTORY_WATCHER_BUILDS=off` makes a watcher never build: the main lane skips
its build step and the build lane exits at start without taking its lock. Use
it on a host whose builds run elsewhere, for example a watcher host that cannot
run the builder's container (`docs/runbooks/station-container.md`). Unset, or
`on`, keeps building. Any other value stops the watcher at start (#447).

On the CodeRabbit resume path, the main lane skips a head that already has a review before the pause check. The build lane does that skip only when the lane is not paused. In the main loop, the main lane always calls `step_build`. The build lane calls `step_build` only when `build_lane_alive` is false. No script sources another file.

## Queue order

The triage queue and the `factory:ready` build pickup share one ranking
(`PRIORITY_JQ_DEF` in `watch.sh`, the same order as `scripts/factory-flagged.sh`):
`priority: next`, then `priority: P0` to `P3`, unprioritised last, then oldest
`createdAt`, repo and number. The labels only reorder; they never make an issue
eligible. `status.md` shows `flagged N` on its queue line.

## State files

State files live under `$FACTORY_WATCH_ROOT/state/` and are not committed. That directory holds per-PR markers, grok output, `events-pending.txt`, `events-sent.log`, `cr-requests.log`, `plan-count-YYYY-MM-DD`, and the flock files `append.lock`, `events.lock`, and `build-claim.lock`.

`webhook.curl` is a curl config in `$FACTORY_WATCH_ROOT`. The watcher never prints it. Without that file, digest lines stay pending.

## Budget file

The budget file is JSON at `FACTORY_BUDGET_FILE`. The watcher reads `max_build_runs_per_week`, `max_build_runs_per_day`, `max_runs_per_loop`, `max_builds_per_cycle`, `max_coderabbit_requests_per_hour`, `max_issues_in_flight`, and `merge_protected_issues`. The older names `max_grok_build_runs_per_week` and `max_grok_build_runs_per_day` still work: they are read only when the new name is absent. `max_runs_per_loop` caps jobs per cycle on the main lane. `max_builds_per_cycle` (default 1; a non-number counts as 1) caps builds per cycle on the build lane (`LANE=build`) instead; builds stay serial within a cycle, and the day and week caps still apply. Budget contents are not committed.

`max_issues_in_flight` counts open issues labelled `factory:building`, `factory:gate`, `factory:review`, or `factory:merge`, one issue once, summed over `FACTORY_REPOS`. A closed issue, or an open issue with another `factory:*` label, is not counted. When the count reaches the cap, new build claims stop. Independent review, the fix path, gate, merge, and the CodeRabbit steps still run. `0` or a missing key means no cap. The number lives only in this budget file and is not committed.

## Ledger

The ledger is a CSV at `FACTORY_LEDGER_FILE` with header `date_utc,kind,repo,issue_or_pr,sessions,api_equiv_usd,result`. Ledgers written with the older `grok_sessions` column (`date_utc,kind,repo,issue_or_pr,grok_sessions,api_equiv_usd,result`) are still read by the metrics scripts. Ledger contents are not committed.

## Swapping a script safely

`swap-early.sh` is the safe swap. It first moves a staged `factory-env.sh.early` into place (keeping the old one as `factory-env.sh.pre-early`), and stops before touching a lane when `$FACTORY_WATCH_ROOT` has no `factory-env.sh`. **The first swap after this change must stage `factory-env.sh.early` together with the lane scripts.** For one lane it waits until that lane's log ends on the cycle sleep, stops that lane, clears its lock holder, copies the live script aside, moves the staged script (the live name with `.early`) into place, and starts it again. The build lane starts with `LANE=build`. The main lane starts with an empty environment list. Run it from `$FACTORY_WATCH_ROOT` after placing the staged script next to the live one.

The lane scripts fence untrusted prompt text with `fence-untrusted.sh` (AGENTS.md section 1). They find it beside the live script, at `../fence-untrusted.sh` when run from a checkout, or in the fresh home-repo main clone `step_triage` already makes. A flat `FACTORY_WATCH_ROOT` deployment therefore needs a copy beside the live scripts for `write_untrusted_block` callers (review, plan, build); without one they keep the older escaped fixed fence, while triage still uses the clone's helper or writes no prompt at all (it fails closed).

## Board settings

`board-sync.sh` copies factory labels onto a GitHub project board. The board is configuration, not committed constants. Set all five, or the script prints `board sync not configured` and exits 0:

| Variable | Meaning |
| --- | --- |
| `FACTORY_BOARD_OWNER` | project owner login |
| `FACTORY_BOARD_NUMBER` | project number |
| `FACTORY_BOARD_PROJECT_ID` | project node id |
| `FACTORY_BOARD_FIELD_ID` | node id of the `factory status` single-select field |
| `FACTORY_BOARD_OPTIONS` | JSON object mapping each status name (`Triage`, `Ready`, `Building`, `Gate`, `Review`, `Merge`, `Release`, `Blocked`, `Done`) to its option id |

It syncs the repos in `FACTORY_REPOS`. `board-sync.sh --once` runs one sync and exits.

Dependabot pinned-SHA fix (#692): before the grok triage, `step_dependabot_triage` runs `dependabot-pin.sh` on each `factory:triage` Dependabot PR. When the PR's only failing required check fails on a test or baseline file that still pins the SHA the PR replaces, and the GitHub API confirms the new SHA is the commit of the tag in the PR's version comment, the pin is swapped and pushed (normal push, as the app bot). Anything else goes to the usual triage and maintainer report. `dependabot-pin.sh` lives in `scripts/` (not here, since `test-watcher-tree.sh` pins this directory's file list) and must sit beside `watch.sh` in the live copy; without it the step does nothing.
