# Changelog

## 2026-12-22 (writable stations work in a fresh clone)

### Fixed

- `scripts/station-run.sh` now gives every writable station (the foreman, a builder, `--writable`) a fresh clone from origin's default branch with a real push URL, whatever the target repo, and mounts only that clone read-write. Before, a foreman or same-repo builder ran in the operator's live checkout and could switch its branch and leave files modified (seen on #520, PR #572). The clone path is printed as `station-run: writable-clone-path <path>`. grok builders are unchanged (`run-work-order.sh` clones itself). Three existing assertions in `scripts/test-station-run.sh` that required running in place were inverted, and a new case covers the foreman and a same-repo builder; these need the maintainer's review (AGENTS.md section 5) (#573).

## 2026-12-22 (Grok roles can run shell commands headless in the station container)

### Fixed

- `adapters/grok/run.sh` now passes `--always-approve` to the `grok` CLI for non-builder roles, as the watcher's own calls do, so foreman, intake and reviewer can run `gh` and `scripts/station-post.sh` inside the station container (the container-only guard, exit 9, is unchanged). A run whose output shows a refused tool call ("a headless run cannot ask for approval") now exits 4 with a `grok-adapter:` message instead of 0 (only the "was not run, as a headless run cannot ask for approval" line counts, so prose that merely quotes the phrase or says "permission required" does not trip it), and grok's own non-zero exit code is kept. The misleading "tool approval off" comment is corrected. New cases in `scripts/test-adapters.sh`; no existing assertion changed (#504).

## 2026-12-22 (watcher resolves CHANGELOG-only merge conflicts itself)

### Changed

- `scripts/watcher/watch.sh` now resolves a DIRTY factory PR whose only conflict is `CHANGELOG.md` without a model call, for ordinary and sensitive PRs alike: it merges `origin/main` into the PR branch and pushes the bot merge commit, using the new `scripts/changelog-merge.sh`. The result is main's file plus the lines the PR added; a new dated section from the PR goes above main's newest section and is re-dated to today (Europe/London), or its `###` subsections merge into an existing bare `## <today>` section. A PR that changes or removes existing CHANGELOG lines, or conflicts on any other file, is left untouched and reported as before. The new head gets a fresh independent review. New `scripts/test-watcher-changelog-conflict.sh` (picked up by the `scripts/test-*.sh` glob; the work order's explicit `test_command` list in `.github/factory.yml` needs the maintainer to add it). Touches watcher code, a protected path, so it needs the maintainer's approval (#705).

## 2026-12-22 (watcher fixes a Dependabot pinned-SHA failure)

### Added

- The watcher now repairs one narrow Dependabot failure: a PR whose only failing required check fails because a test or baseline file pins the exact SHA the PR replaces. New `scripts/dependabot-pin.sh` confirms through the GitHub API that the PR's new SHA is the commit of the tag in the PR's version comment, then swaps that pin (and nothing else) in a test or baseline file and commits it as `software-factory-line[bot]`; `step_dependabot_triage` pushes it with a normal push. A tag/SHA mismatch, a second failing check, a pin outside test or baseline files, or no version comment leaves the PR to the existing triage and maintainer report, unchanged. New offline `scripts/test-watcher-dependabot-pin.sh` (matching pin, mismatch, unrelated failure). Touches watcher code (`scripts/watcher/**`), a protected path (AGENTS.md section 5), so it needs the maintainer's approval; `agents.test_command` in `.github/factory.yml` is unchanged and the `tests` job picks the new script up by glob (#692).

## 2026-12-22

### Security

- Station and work-order containers can no longer reach the Docker daemon of the Compose watcher's `dind` sidecar. The daemon listens on port 2375 without authentication, and a container on `factory-egress` could reach it through the bridge gateway, start containers outside the allowlist and mount the shared volumes. The `dind` entrypoint in `containers/watcher/compose.yaml` now accepts the port only from loopback and the Compose network, and the daemon does not start if the rules cannot be added. `containers/watcher/dind-setup.sh` probes the daemon from a station container on every start; if it connects, or the check cannot run, it removes the egress proxy and does not become ready. Deploy with `docker compose up -d --build` while both lanes are idle, because it recreates `dind`. New cases in `scripts/test-watcher-compose.sh`; no existing assertion changed.

### Fixed

- A FIX verdict from the independent review is shown to complete the fix and re-review loop with `FACTORY_PROVIDER=claudecode`, on ordinary and sensitive PRs alike: `scripts/test-watcher-review-retry.sh` gains a FIX round trip (fix run through the claudecode adapter, round counted, push, new head left without a verdict so it is reviewed again). The 3-round cap and `scoped_fix_enforce` are unchanged, and `scripts/watcher/watch.sh` needed no code change. Existing tests: none changed, new cases only (#703).

### Added

- `python -m factory_tui --snapshot FILE` opens a read-only full-screen Textual app showing the header and the five sections from `factory_tui/model.py`; `q` quits. Issue and PR text renders as plain text (`[bold]x[/]` shows literally). Textual is pinned in `requirements.txt`; new `factory_tui/test_app.py` drives it headless with the pilot and skips when `textual` is not importable. Existing tests: none changed (#751).

## 2026-12-18

### Added

- Line audit report `audits/2026-12-18.md` (#21).

## 2026-12-17 (PR metrics split human review wait)

### Added

- `scripts/factory-pr-metrics.sh` now prints time to first human review (median, p75, over 24h, sample, omitted) separately for agent-authored PRs (`[bot]` logins and GitHub Apps) and human-authored PRs. It also prints the wait before a human picks a PR up apart from the time in human review (first human event to first human approval or changes-requested review). The bot rule is unchanged and the overall rows stay. It now asks `gh pr list` for the `author` field. New cases in `scripts/test-factory-pr-metrics.sh` (fixture data and new cases only; no existing assertion changed except the `gh pr list --json` field list) (#652).

## 2026-12-17 (usage limit pauses the lanes)

### Fixed

- A build, triage or foreman run that stops on the provider usage limit ("You've hit your 5-hour limit · resets …") no longer blocks the issue: it stays `factory:ready` (or `factory:triage`), no blocked comment or `needs-scott` entry is written, and the reset time is recorded in `state/provider-pause-until`. Both lanes skip provider calls, with one log line per cycle, until it passes. A provider exit 127 is reported once as a host problem and does not block the issue. `scripts/run-work-order.sh` now echoes the limit message on its exit 3. New `scripts/test-watcher-usage-limit.sh`; existing tests: none changed (#690). Review fixes: only the provider's own error fields or the `run-work-order: usage limit:` line count as a limit (never free model output), the pause is capped at about 6 hours, dated reset times are handled, every provider caller honours the pause, a missing binary backs off, and the pause file write is locked and keeps the later time. The maintainer must add `scripts/test-watcher-usage-limit.sh` to `agents.test_command` (`.github/factory.yml` is protected, so it is not changed here).

## 2026-12-17

### Fixed

- The sensitive-PR changelog resolve snapshots the PR's own files from the auto-merge (index stage 0) before the resolver runs, so a clean auto-merge of a file `main` also changed is no longer refused (#778).
- The work-order token covers the issue's repo too (#779): `gh-app-token.sh` accepts repeated `--repo` (one owner,
  every name in the `repositories` array; a malformed name or mixed owners warns and mints nothing), and
  `apply_factory_gh_app_token` requests `repo` plus `issue_repo` when they differ, so cross-repo post-backs work again.

### Added

- `scripts/watcher/watch.sh`: the watcher keeps sensitive PRs up to date with `main` as the App bot (#773).
  Group A (sensitive only through test files) is treated like an ordinary PR whatever its verdict: BEHIND is
  updated via `update-branch` with `expected_head_sha`, DIRTY with only `CHANGELOG.md` conflicting goes to the
  CHANGELOG-only Grok resolve, any other conflict records needs-scott naming the files. No CodeRabbit commands.
  Group B (protected path, CI file, lockfile) is handled only on an independent PASS for the head with green
  required checks; other conflicts name the files and warn that a maintainer push blocks approval
  (`require_last_push_approval`). One update per head and base pair, and the PR's own files outside
  `CHANGELOG.md` must be byte-identical after an update or the push is refused. The new head is reviewed again.
  Without the App token (`GH_TOKEN` not `ghs_*`) a sensitive PR is handed to the maintainer as before (same
  `crconflict-sens-...` needs-scott key for DIRTY) instead of being skipped.
  New `scripts/test-watcher-sens-update.sh`; the maintainer must add it to `agents.test_command`.

## 2026-12-17 (agent merges on)

### Changed

- `.github/factory.yml`: `agents.merge: true`, at the maintainer's request on 2026-12-17 (his "yes" on
  #542, 2026-12-08, once #152 and #209 closed). The `factory-main` ruleset now enforces required checks,
  one approving review and code owner review on main, which was the condition for turning it back on.
  Ordinary, non-protected `factory/` PRs only; protected PRs and ESCALATE verdicts stay with the
  maintainer. README and `stations/run-factory.md` no longer say merging stays with the maintainer, and
  `scripts/test-gh-app-token.sh` now asserts `merge: true`.

## 2026-12-17 (archive changelog entries before 2026-12-01)

### Changed

- Moved every `CHANGELOG.md` section dated before 2026-12-01, plus the old `[Unreleased]` section (all October items), verbatim into `docs/changelog-archive.md`, and linked it from the bottom of `CHANGELOG.md`. The file was about 130,910 bytes, at the 131,072-byte environment-variable limit the reusable changelog check hits; text moved only, no entry edited (#774).

## 2026-12-16 (skip CodeRabbit triggers on a bot-only watcher)

### Fixed

- `watch.sh` skips `@coderabbitai` triggers when the host has no personal `gh` login, instead of failing them every cycle. CodeRabbit ignores bot accounts, so triggers post with the host's own login, and the compose watcher is bot-only and has none: since the move to containers every trigger logged `comment failed` / `crresume failed` and CodeRabbit was never resumed. A skipped trigger now returns 2 (skipped, like the hourly cap), so no marker is written. It is recorded once per PR and command in `needs-scott.md` for the maintainer to post by hand, and `cr triggers off` is logged once per process. Ordinary comments still post with the App token, and a watcher with a personal login behaves as before. The resume pair records both the resume and review commands, and a skipped `autopilot stop` no longer logs `autopilot stop failed`. Tests in `scripts/test-watcher-cr-login.sh`.

## 2026-12-16 (one repo-scoped token per work order)

### Changed

- `scripts/gh-app-token.sh --repo owner/name` mints a fresh installation token whose request body names only that repository, refuses one expiring more than an hour (plus 2 minutes of clock skew) away, and neither reads nor writes the token cache, so the next run mints again. `scripts/run-work-order.sh` passes the order's repo. New cases in `scripts/test-gh-app-token.sh`; existing tests: none changed (#213).

## 2026-12-16 (note Harden-Runner inheritance in changelog.yml)

### Changed

- `.github/workflows/changelog.yml` now carries a comment saying the job inherits Harden-Runner (audit mode, pin set by the callee) from the called gh-factory workflow, which a `uses:` job cannot add itself. Comment only: same `uses:` pin, permissions and triggers; no existing test assertion changed (#273).

## 2026-12-16 (factory proposes Size and done-checks)

### Changed

- The planner prompt in `scripts/watcher/watch.sh` now asks for `Size: S|M` and checkable `- [ ]` done-checks on every child issue. `agents/roles/intake.md` tells intake to propose missing Size and done-checks in the issue body (marked `<!-- factory-proposal -->`) before asking. `scripts/triage-ask.sh` documents that App-written body fields count; Size L and targets outside `FACTORY_REPOS` are still refused. New cases in `scripts/test-triage-ask.sh` and new `scripts/test-watch-plan-fields.sh`; existing tests: none changed (#618).

## 2026-12-16 (failed independent-review runs retry)

### Fixed

- `scripts/watcher/watch.sh`: an independent-review run with missing or unparseable output (including the provider usage-limit message) is now a failed run, not an ESCALATE verdict. It posts no PR comment and is retried on a later cycle, up to 3 attempts per head; after the third the maintainer is told once and that head is not retried. Real ESCALATE verdicts are unchanged. New `scripts/test-watcher-review-retry.sh`; the one assertion pair in `scripts/test-ir-verdict-parse.sh` that expected the old "Review did not return a usable verdict." ESCALATE text now expects a failed run (maintainer-approved 2026-12-14) (#702).

## 2026-12-16 (list Tessel in README)

### Changed

- README.md's "How the pieces fit" table gains a Tessel row for `adamsuk/tessel` (private, enrolled 2026-12-13), after the Cue row. Docs only (#707).

## 2026-12-16 (root .gitignore)

### Fixed

- New root `.gitignore` for `__pycache__/`, `*.py[cod]`, `.pytest_cache/`, `.mypy_cache/`, `.ruff_cache/`, `.venv/` and `venv/`, so `git add -A` in a build no longer commits Python bytecode that later rebuilds "edit" and `run-work-order.sh` treats as edits to existing tests. `containers/watcher/.gitignore` is unchanged (#769).

## 2026-12-15 (Python venv in the tests container)

### Fixed

- `run-work-order.sh` mounts the default Python setup's venv (`<clone>.venv`, beside the clone) into the station tests container and puts its `bin` first on `PATH`. Since tests moved into the image (#694), every Python target failed with `python: command not found`, because only the clone was mounted and the host `PATH` is dropped.

## 2026-12-14 (station 06 Artifact definition)

### Added

- `docs/stations/06-artifact.md`: owner, input, output and a definition of done made of checks a person can run, plus which enrolled repos meet it today. Linked from `stations/README.md`. Docs only (#616).

## 2026-12-14 (offline report of retirable work orders)

### Added

- `scripts/stale-work-orders.sh <outcomes.json>`: a read-only, offline report that sorts work orders into "candidate to retire" (a related PR has a non-null `merged_at` and the filename appears nowhere outside `agents/work-orders/`) and "keep", with a one-line reason each. Missing or incomplete records are keep; `issue_state` and `merge_allowed` never affect the result. No network, no credentials, no writes. Tests in `scripts/test-stale-work-orders.sh`; CI runs every `scripts/test-*.sh`, so no workflow change (#283).

## 2026-12-14 (enrol cue)

### Changed

- `adamsuk/cue` joins the default repo list in `scripts/triage-ask.sh` and `scripts/triage-apply-answers.sh` (used when `FACTORY_REPOS` is unset), so a triage answer naming it is applied; both scripts' comments now say "eight-repo default". New cases in `scripts/test-triage-ask.sh` and `scripts/test-triage-apply-answers.sh` cover it (existing tests: one loop list extended, no assertion changed or removed). The README lists cue as a delivery repo. cue gets its own `.github/factory.yml`, `AGENTS.md`, `CHANGELOG.md` and CI in its onboarding PR. Operator follow-up: add `adamsuk/cue` to `FACTORY_REPOS` on the factory host and install the GitHub App on it.

## 2026-12-14 (in-flight cap counts every open issue)

### Fixed

- The watcher's in-flight build cap now counts every open `factory:building`, `factory:gate`, `factory:review` and `factory:merge` issue, however many other issues are open: one `gh issue list --label` query per label, merged and deduped by number, instead of the first 300 open issues. Still fails closed if a query fails. New case in `scripts/test-watcher-in-flight.sh`, no existing assertion changed (#562).

## 2026-12-14 (watcher window and interval from factory-env.sh)

### Fixed

- `watch.sh` no longer disagrees with itself: `usage` said every 10 minutes, 08:00 to 22:00, while the loop slept 180 seconds inside 07:00 to 24:00. The window, time zone and cycle sleep are now `FACTORY_WATCH_HOURS`, `FACTORY_WATCH_TZ` (new, default `Europe/London`) and `FACTORY_WATCH_SLEEP` (new, default `180`), read once in `scripts/watcher/factory-env.sh` and used by the window check, status text, log lines and `usage`. Documented in `scripts/watcher/README.md`. New case in `scripts/test-watcher-env.sh`, no existing assertion changed. Touches `scripts/watcher/**` (protected), so it needs the maintainer's review (#522).

## 2026-12-14 (opencode back-end works inside the builder container)

### Fixed

- `run_opencode_builder` in `scripts/run-work-order.sh` mounts its prompt file (`$dir.opencode-prompt.txt`, a sibling of the clone) read-only into the container with `add_container_ro_file`, and runs the image's own `opencode` by name instead of the host-resolved path, as #576 did for claude. New case in `scripts/test-run-work-order-llm.sh` (#577).

## 2026-12-14 (factory TUI snapshot collector)

### Added

- `factory_tui/collect.py`: `snapshot()` builds the TUI model snapshot read-only from watcher state under `$FACTORY_HOME` (heartbeat and status files, budget and ledger, `needs-scott.md` build-fail reasons, log tails), one `gh api graphql` call per repo in `FACTORY_REPOS`, and `scripts/pr-status.sh` for open factory PRs. A missing or unreadable source gives an empty section. `factory_tui/test_collect.py` runs against a fixture state directory and a stub `gh`, and `scripts/test-factory-tui.sh` runs it (#713).

## 2026-12-14 (station image ShellCheck matches CI)

### Fixed

- The station image installs ShellCheck 0.11.0 from the official release, pinned and digest-verified to the version the ShellCheck CI job uses, instead of Debian's 0.10.0. Since work orders run `agents.test_command` inside the image (#164), 0.10.0 failed every build on main's own test scripts: it reports SC2317 where 0.11.0 reports SC2329, which those scripts already disable. `scripts/build-station-image.sh` holds the pin; `scripts/test-station-image-packages.sh` fails if it drifts from `lint.yml` or if ShellCheck comes back from apt. Checked by building the image and running the full `test_command` in it (exit 0).

## 2026-12-14 (prompt task set guards AGENTS.md and role briefs)

### Added

- `scripts/test-prompt-tasks.sh`: an offline task set (`gh`, `grok`, `curl` denied) that checks `AGENTS.md` keeps its rule sections and anchors, the builder prompt keeps its key rules, and every role brief keeps its required sections. It runs `scripts/lint-prompts.sh` in the same script, prints `ok:` or `FAIL:` per task, and exits non-zero on any failure. Proofs run it against a deliberately broken fixture (`scripts/fixtures/prompt-tasks-broken/`) and two broken copies. The existing `tests` job picks it up through its `scripts/test-*.sh` glob, so no workflow change; `scripts/test-harness-eval.sh` is unchanged (#230).

## 2026-12-14 (Test assertions fails on an added skip)

### Added

- `scripts/check-test-assertions.sh` now also fails when a PR adds a skip (an early `exit 0`, `if false`, or a commented-out test case) to an existing `scripts/test-*.sh`, unless `approved-test-change` is present. New test scripts are unaffected. Fixtures added to `scripts/test-check-test-assertions.sh` (#651).

## 2026-12-14 (tests run inside the station image)

### Changed

- `scripts/run-work-order.sh` now runs the work order's `test_command` in the station image (same runtime, image and restricted network as the builder, only the clone mounted, no model credential or GitHub token), so the box and CI share GNU `find` and `date`, jq 1.7+ and python3 with PyYAML. The Containerfile names `coreutils` and `findutils` explicitly. `agents.test_command` in `.github/factory.yml` runs every `scripts/test-*.sh` again. Its `HOME` and `TMPDIR` tmpfs mounts allow exec, because the suites run stub programs they write there (without it 41 of 68 suites failed in the image). New `scripts/test-run-work-order-tests-container.sh`; `scripts/test-station-image-packages.sh` gains a check that the image installs coreutils, findutils, jq, python3 and python3-yaml; no existing assertion changed or removed (#164).

## 2026-12-14 (production environment named in station 07)

### Changed

- `docs/stations/07-release.md` now names the `production` environment with the maintainer as required reviewer and links the rollback practise log; the rollback runbook states anyone on call can roll back without a second approval. Docs only: the environment itself is a maintainer settings step, not yet created by this change (#646).

## 2026-12-14 (audit-triage keeps every matched candidate's evidence)

### Fixed

- `scripts/audit-triage.sh` marks its issue comments per parent and candidate, so a second candidate matching the same open issue is no longer dropped. Re-runs still do not double-post, and the old parent-only marker is still recognised (#267).

## 2026-12-14 (audit-triage rejects a malformed list item)

### Fixed

- `scripts/audit-triage.sh` now exits 7 with a clear message on an unindented list-like line (`1) Title`, `+ `, `####`) that is not an accepted item start, instead of folding it into the previous candidate's body. New fixture tests in `scripts/test-audit-triage.sh`; existing assertions unchanged (#270).

## 2026-12-14 (stale flag in pr-status.sh)

### Added

- `scripts/pr-status.sh` prints `stale=<days>` before `verdict=` for an open pull request whose latest commit and latest review are both more than 7 days old. The verdict is unchanged. New cases in `scripts/test-pr-status.sh`; no existing assertion changed (#534).

## 2026-12-14 (factory TUI data model)

### Added

- New `factory_tui/` package: standard-library snapshot dataclasses plus pure `header(snapshot)` and `sections(snapshot)` in `model.py`, a sample `fixtures/snapshot.json`, tests in `factory_tui/test_model.py` and `scripts/test-factory-tui.sh`. No UI yet (#712, epic #697).

## 2026-12-14 (triage can move an issue from blocked to ready)

### Fixed

- `station-post.sh triage` no longer refuses (exit 4) a status that differs from an earlier triage comment when the maintainer (`FACTORY_APPROVER_LOGIN`, else the repo owner) commented after the latest triage comment. It then posts the new triage comment and sets `factory:ready` or `factory:blocked`. Without such a comment the exit 4 refusal stays. New cases in `scripts/test-station-post.sh`; no existing assertion changed (#639).

## 2026-12-13 (attestation metrics script)

### Added

- `scripts/attestation-metrics.sh --repo OWNER/REPO [--limit N]` is a read-only report of the station 06 metric "share of releases with a verified attestation". It downloads each of the last N published releases' assets, runs `gh attestation verify` on them, prints `<tag> verified|unverified|no-assets` per release and a `verified X/N` summary. New `scripts/test-attestation-metrics.sh` (not in CI config, a protected path) (#615).

## 2026-12-13 (reviewer brief matches the watcher's review record)

### Fixed

- `agents/roles/reviewer.md` no longer says `scripts/watcher` skips the four-field review record; it describes what `ir_post_comment` posts. `t_ir_record` now asserts the comment carries the full 40-character head SHA (#653).

## 2026-12-13 (one entry point for agent calls)

### Added

- `scripts/run-agent.sh` runs an agent call for grok, claudecode, opencode or stub through `adapters/<provider>/run.sh`, taking the provider from `--provider` or `FACTORY_PROVIDER`, and exits 2 with a clear message for an unknown one. New cases in `scripts/test-watcher-provider.sh`; existing tests: none changed (#633).

## 2026-12-13 (release source archives are attested)

### Added

- New `.github/workflows/release.yml` builds the source archive on a published release or `v*` tag, attests it with `actions/attest-build-provenance`, and fails the release if `gh attestation verify` fails; the archive is uploaded only after verify passes. New offline `scripts/test-release-attestation.sh` checks the shape. The station image is not attested (#654).

## 2026-12-13 (serialize audit triage per research-cycle parent)

### Fixed

- Two sub-issues of one research-cycle parent closing close together can no longer both triage and close that parent. The `triage` job in `.github/workflows/line-audit.yml` now runs in a per-parent concurrency group, and `scripts/audit-triage.sh` backs off (exit 0, no writes) when the parent is already closed. New cases in `scripts/test-audit-triage.sh`; none changed (#266).

## 2026-12-13 (watcher token cannot expire mid-cycle)

### Fixed

- `scripts/gh-app-token.sh` takes `FACTORY_GH_TOKEN_MIN_TTL` (seconds, default 300) and mints a fresh token when the cached one has less left. `scripts/watcher/watch.sh` asks for 3000 s at cycle start and refreshes with 900 s before each lane stage, so a 40 to 45 minute cycle no longer ends in HTTP 401. New cases in `scripts/test-gh-app-token.sh`; existing tests: none changed (#687).

## 2026-12-13 (protect watcher and container code)

### Changed

- AGENTS.md §5 and `scripts/protected-paths.sh` now protect `scripts/watcher/**`, `scripts/watcher-preflight.sh`, `scripts/build-station-image.sh` and `containers/**`, so a PR touching them goes to the maintainer. New cases in `scripts/test-protected-paths.sh`, no existing assertion changed (#585).

## 2026-12-13 (grok builder container honours the grok settings)

### Fixed

- `build_container_command` in `scripts/run-work-order.sh` now mounts `FACTORY_GROK_BIN` read-only at `/usr/local/bin/grok` and, with no `XAI_API_KEY`, `FACTORY_GROK_AUTH_FILE` read-only into a tmpfs `/factory-home/.grok`, with the same checks and exit 9 messages as `scripts/container-env.sh`. Builds with a subscription login no longer exit 127. Nothing changes when neither is set. New cases in `scripts/test-run-work-order.sh`; existing tests: none changed (#682).

## 2026-12-11 (progressive release in station 07)

### Added

- `docs/stations/07-release.md` now has a progressive-release section: separate deploy from release, start with a small share of traffic, widen on a named signal, and roll back automatically when a guardrail breaks. It links the 2026-11-12 `activity-feed` canary drill and says software-factory has no production deploy. Docs only (#650).

## 2026-12-11 (station containers can install npm packages)

### Changed

- The egress proxy now allows `registry.npmjs.org`, so a builder can run `npm ci` for a Node repo's tests (line and viva builds stalled on refused CONNECTs). The station image sets `npm_config_ignore_scripts=true`, so no dependency install script runs beside the GitHub and model credentials. Runbook table updated. New case in `scripts/test-build-station-image.sh` checks both; existing tests: none changed.

All notable changes to this repo are documented here.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).

## 2026-12-11 (builder refuses to push a diff over the size/M line)

### Added

- `scripts/run-work-order.sh --push` measures its branch diff against the merge base with `origin/<base>` (added plus deleted lines, `agents/work-orders/` left out). Over 200 lines (`m_lines` in `size-label.yml`, read not changed) it pushes nothing and opens no pull request: it comments that the change is too large for one work order, moves the issue to `factory:blocked` through `scripts/station-post.sh blocked`, and exits 10. `scripts/test-run-work-order.sh` covers a diff under the line (pushed) and one over it (not pushed, issue blocked) (#655).

## 2026-12-11 (test-watcher-tree.sh is locale independent)

### Fixed

- `scripts/test-watcher-tree.sh` sorts the `scripts/watcher` file list with `LC_ALL=C sort`, so the exact-tree check passes outside the C locale (`README.md` no longer sorts after `push-protected.sh`). The expected list and the assertion are unchanged. No other `scripts/test-*.sh` compares `sort` output with a fixed list (#574).

## 2026-12-11 (watcher requeues orphaned factory:building issues)

### Fixed

- At build-lane startup the watcher (`requeue_orphaned_building` in `scripts/watcher/watch.sh`, which `watch.new.sh` runs) now moves an open `factory:building` issue back to `factory:ready` when no open PR comes from a `factory/<num>-*` branch and no open PR body closes or references it. It logs `requeue orphaned building <repo>#<num>` and posts one short comment. It runs under `state/build-claim.lock`; dry-run only logs. An issue with an open PR (for example an approved fix round) is left alone. This frees `max_issues_in_flight` after a restart mid-build. New `scripts/test-watcher-orphan-building.sh` (not yet in the `factory.yml` test command, a protected path) (#662).

## 2026-12-10 (station image installs ripgrep)

### Fixed

- `containers/station/Containerfile` now installs `ripgrep`, so opencode's `grep` and `glob` tools work inside a station. New offline `scripts/test-station-image-packages.sh` fails if it is dropped (#632).

## 2026-12-10 (Ollama egress docs for shell-started watchers)

### Changed

- `adapters/README.md` ("Local models (Ollama)"): `FACTORY_EGRESS_ALLOW_EXTRA` is read only by `containers/watcher/dind-setup.sh` (the Compose watcher). Added the steps for a shell-started watcher, which uses the Quadlet proxy: add the host to `containers/egress-proxy/allowlist.txt` (baked into the image), rebuild, restart `factory-egress-proxy.service` (#631).

## 2026-12-10 (watcher records a red check before it starts a fix)

### Added

- The live watcher now runs `scripts/gate-issue.sh` before the CI fix path (`record_red_check` in `scripts/watcher/watch.sh`), so `<work-order>.red-record` gets one `<name> <new|seen-before> maintainer` line per red required check. A `new` failure still goes to the fix path while rounds remain; a `seen-before` failure (gate-issue reports `blocked` and no check is new) starts no second fix. If `gate-issue.sh` is missing or fails, or the branch is not `factory/<N>-*`, the fix path goes on as before. The 3-round cap is unchanged. New `scripts/test-watcher-red-record.sh` with fake gh output; no existing test changed (#227).

## 2026-12-09 (opencode builds use the operator's provider config)

### Fixed

- An opencode build now sees the operator's `OPENCODE_CONFIG_CONTENT`, so a build can run on a keyless LAN Ollama. `run_opencode_builder` in `scripts/run-work-order.sh` keeps only that config's provider and model keys (`$schema`, `provider`, `model`, `small_model`, `enabled_providers`, `disabled_providers`) and applies the builder's `permission` and `autoupdate` on top, so the deny rules cannot be loosened. Anything that is not a JSON object stops the build before opencode starts, without printing it. The merged config reaches the builder container by name (`--env OPENCODE_CONFIG_CONTENT`), never on argv. New cases in `scripts/test-run-work-order.sh` and `scripts/test-run-work-order-container.sh`; none changed (#628).

## 2026-12-09 (station 07 release procedure)

### Added

- `docs/stations/07-release.md`: the station 07 release procedure. Input `factory:release`, Scott approves production, the approval comment records approver, environment name and deployment id, a successful deploy hands a `factory:done` candidate to 08 Observe, and a failed approval or deploy sets `factory:blocked` with a comment naming why and who must act. Links the rollback runbook. Docs only (#607).

## 2026-12-09 (station 05 review page)

### Added

- `docs/stations/05-review.md`: station 05 Review's owner, input, output, labels, depth rule, open-PR cap, success metrics (with the script for each) and definition of done, linking to the briefs and scripts (#605).

## 2026-12-09 (watcher counts only the latest run per check)

### Fixed

- The watcher's `checks_report` counted every run in `statusCheckRollup`, so a superseded failure (a re-run) kept a green PR at "CI failing". It now keeps only the latest run per check (check runs by `name`, status contexts by `context`, latest by `completedAt`/`startedAt`) before counting ok, pending and bad. New `scripts/test-checks-report.sh`; CI runs every `scripts/test-*.sh`, so no workflow change (#624).

## 2026-12-08 (model per job kind, one agent run at a time)

### Added

- Optional `FACTORY_MODEL_BUILD`, `_FIX`, `_CONFLICT`, `_REVIEW`, `_TRIAGE`, `_PLAN` and `_FOREMAN` overrides. The watcher resolves one model per run, falling back to `FACTORY_MODEL`, and forwards it to the station as `FACTORY_MODEL`. Builds export it to `run-work-order.sh`, which forwards it into the builder container and passes it as `--model` to the opencode and Claude Code builders. CHANGELOG-only conflict resolution now runs the `FACTORY_PROVIDER` adapter as builder, like fix, so `FACTORY_MODEL_CONFLICT` applies. The adapters do not change.
- Opt-in `FACTORY_SINGLE_AGENT_RUN=1`: both lanes share one `flock` on `state/agent-run.lock`, held for every agent run including run-work-order builds. A wait longer than `FACTORY_AGENT_LOCK_WAIT` seconds (default 300) defers the job to the next cycle instead of failing it. The ledger row is written before the lock is released, agent processes do not inherit the lock, and station containers are labelled `factory.station=1` so one left running by a watcher that died mid-run is stopped before the next run.
- Both pass through `containers/watcher/compose.yaml` to both lanes and are documented there, in `.env.example` and in `scripts/watcher/README.md`. With neither set nothing changes. New `scripts/test-watch-model-per-kind.sh`; `scripts/test-watcher-compose.sh` gains assertions for the new variables, none changed (#617).

## 2026-12-08 (opencode on a local Ollama)

### Added

- The station image installs a pinned opencode CLI (`OPENCODE_VERSION` in `scripts/build-station-image.sh`); the station tag is now `localhost/factory-station:claude-2.1.322-opencode-1.19.6-gh-2.103.3`. **Hosts must rebuild and export the new tag as `FACTORY_CONTAINER_IMAGE`.** For `FACTORY_PROVIDER=opencode`, `scripts/container-env.sh` forwards `OPENCODE_CONFIG_CONTENT` and `FACTORY_MODEL` by name, and a set `OPENCODE_CONFIG_CONTENT` stands in for an API key, in `scripts/watcher-preflight.sh` too. `containers/watcher/dind-setup.sh` appends the space-separated EREs in `FACTORY_EGRESS_ALLOW_EXTRA` to the proxy allowlist as written, with no glob expansion (unset changes nothing); compose passes it to `dind-setup` from `containers/watcher/.env`. See "Local models (Ollama)" in `adapters/README.md`. Existing test changed only for the new tag shape in `scripts/test-watcher-compose.sh` (#596).

## 2026-12-08 (build lane builds per cycle)

### Added

- Optional budget key `max_builds_per_cycle` (default 1, non-numbers 1) sets the build lane's `LOOP_CAP` in `refresh_counts` instead of the hard-coded 1. The main lane still reads `max_runs_per_loop`; day and week caps are unchanged. New `scripts/test-watch-build-cap.sh`; CI runs every `scripts/test-*.sh`, so no workflow change (#610).

## 2026-12-14 (watcher conflict call site on the provider seam)

### Changed

- Tests and a comment only, no behaviour change (#406, part of #400). The watcher's `conflict` call site (the CHANGELOG.md merge-conflict resolver) was already routed through the provider seam on main by #617: it runs the adapter for `FACTORY_PROVIDER`, looked up in the home-repo clone with the target-repo checkout passed as `--workdir`, with role `builder` like `fix`. This change adds a comment at that call site in `scripts/watcher/watch.sh` and new cases in `scripts/test-watcher-provider.sh` that pin the routing. Existing tests: new cases added only, no assertion changed. `watch.new.sh` has no conflict call site and is untouched.

## 2026-12-08 (fix call site on the provider seam)

### Changed

- The watcher's `fix` call site (`run_grok fix`) now goes through the provider seam like triage, review, plan and foreman: with `FACTORY_PROVIDER` set to a non-grok provider it runs `adapters/<provider>/run.sh` with role `builder` (the role that may write to a clone), the adapter taken from the home-repo clone and the PR checkout passed as `--workdir`, with the same sandbox, mounts and deny rules. With it unset or `grok` the grok command line is unchanged. `watch.new.sh` sources `watch.sh`, so both lanes change. Fix-loop rules (AGENTS.md §4, §10.3) are unchanged. New cases in `scripts/test-watcher-provider.sh`, no existing assertion changed (#407).

## 2026-12-08 (watcher image can build Python repos)

### Fixed

- The watcher image installed `python3` without `python3-venv`, so `setup_python` (`python3 -m venv`) failed with rc=6 on every Python build. `containers/watcher/Containerfile` now installs `python3-venv`, and ShellCheck 0.11.0 with the same version and SHA256 check as `.github/workflows/lint.yml`. `resolve_with` in `scripts/test-run-work-order.sh` now also unsets `FACTORY_CONTAINER_IMAGE` (unset only, no assertion changed). New `scripts/test-watcher-image-venv.sh` guards both Containerfile changes; CI runs every `scripts/test-*.sh`, so no workflow change (#601).

## 2026-12-07 (watcher picks up flagged work first)

### Added

- The watcher orders the triage queue and the `factory:ready` build pickup by one ranking: `priority: next`, then `priority: P0` to `P3`, unprioritised last, then oldest `createdAt`, repo and number. `scripts/factory-flagged.sh` uses the same ranking. The labels only reorder; eligibility, focus, budgets and in-flight caps are unchanged, and `priority: next` never makes an issue eligible. `status.md` shows a `flagged N` count. New `scripts/test-watch-priority.sh` (CI runs every `scripts/test-*.sh`, so no CI config change); new case in `scripts/test-factory-flagged.sh`, no existing assertion changed (#598).

## 2026-12-07 (triage station gets the bot's GitHub token)

### Fixed

- The watcher's triage runs could not post their comment or set labels, because `run_grok` cleared `GH_TOKEN` for the `triage` kind while its prompt tells the agent to use `gh`; issues stayed at `factory:triage` and each retry spent a budget run. The decision is now one function, `run_grok_gets_gh_token`: `triage`, `foreman`, `plan` and `dependabot-triage` (the kinds whose prompts call `gh`) get `GH_TOKEN` only when `FACTORY_GH_APP_ID` is set and the token is a `ghs_` installation token (#210), for every provider. `dependabot-triage` was grok-only before, though its prompt runs `gh pr checks` whichever provider runs it. `review`, `fix` and `conflict` still never get it. New `scripts/test-watch-gh-token.sh`, which also checks every prompt that calls `gh` against the forwarded set; existing tests: none changed (#599).

## 2026-12-05 (watcher reads plain-text adapter replies)

### Fixed

- With `FACTORY_PROVIDER=claudecode` the watcher's parsers could not read the adapter's plain-text reply, so every independent review escalated as "not parseable" and Dependabot triage re-ran every cycle. `run_grok` now wraps a non-JSON adapter reply as `{"result": "<reply>"}` (`wrap_plain_reply`); a JSON object, and the whole `grok` path, is left unchanged. New `scripts/test-watcher-plain-reply.sh`; existing tests: none changed (#589).

## 2026-12-05 (compose watcher can git push)

### Fixed

- The watcher entrypoint (`containers/watcher/entrypoint.sh`) now gives git a credential helper for `https://github.com` that runs `gh auth git-credential`, through `GIT_CONFIG_COUNT` / `GIT_CONFIG_KEY_n` / `GIT_CONFIG_VALUE_n`, so builds and `watch.sh` pushes authenticate with the bot's `GH_TOKEN` in both lanes. Before this every push in the compose watcher failed with "could not read Username". Entries the operator already set in `GIT_CONFIG_*` are kept; nothing is written to disk. New cases in `scripts/test-watcher-compose.sh`; existing tests: added cases only, no assertion changed (#591).

## 2026-12-04 (watcher working hours from an env var)

### Added

- `FACTORY_WATCH_HOURS` (`HH-HH`, Europe/London, start inclusive, end exclusive, `24` allowed as the end) sets the watcher's working-hours window for both lanes, `board-sync.sh` and `autopush.sh`, through shared helpers in `scripts/watcher/factory-env.sh`. Unset or empty keeps `07-24`. An invalid value fails `scripts/watcher-preflight.sh` (the compose entrypoint exits 66) and fails closed in the watcher. Log, status and header text show the configured window instead of the hard-coded one. New `scripts/test-watcher-hours.sh` and preflight cases; existing tests: added cases only, no assertion changed (#587).

## 2026-12-04 (appended tests are not a protected-path hit)

### Fixed

- `scripts/run-work-order.sh` no longer stops with exit 4 when a build only adds lines to an existing test file. A modified test file is a hit only if its diff deletes or changes a line, or an added line skips or focuses tests (`.only(`, `.skip(`, `xit(`, `xdescribe(`, `test.todo(`, `skip:`, `@pytest.mark.skip`, `@unittest.skip`, `t.Skip(` and similar). Deleted and renamed test files and every `protected-paths.sh` path stay hits. New cases in `scripts/test-run-work-order.sh`; existing tests: added cases only, no assertion changed (#583).

## 2026-12-04 (compose watcher builds can commit)

### Fixed

- The watcher entrypoint (`containers/watcher/entrypoint.sh`) exports a git identity, `factory-watch` / `factory-watch@users.noreply.github.com`, for both lanes, so a build can commit in any clone; an identity the operator already set in the environment is kept. `scripts/run-work-order.sh` now checks the identity in the work-order clone, before the builder runs, and exits 2 with the same message when it is missing, instead of failing after a full build. New cases in `scripts/test-watcher-compose.sh` and `scripts/test-run-work-order.sh`; existing tests: added cases only, no assertion changed (#581).

## 2026-12-04 (builder CLI lives in the image)

### Fixed

- `scripts/run-work-order.sh` no longer requires the provider CLI (`claude`, `opencode` or `grok`) on the calling host's `PATH` when `FACTORY_CONTAINER_IMAGE` is set: the builder runs the image's own CLI, and the compose watcher image carries none, so every build there exited 2 with `claude not found`. With no image set the run still exits 2 naming the CLI. New cases in `scripts/test-run-work-order-llm.sh`; existing tests: added cases only, no assertion changed (#579).

## 2026-12-04 (build foreman follows the provider)

### Changed

- The watcher's `foreman` (build) call site now goes through the provider seam like triage, review and plan: with `FACTORY_PROVIDER` set to `claudecode` or `opencode` it runs that adapter as the foreman role in the station container, with the orders directory mounted read-write and the same sandbox for every provider; unset or `grok` keeps the same grok command line. `scripts/watcher-preflight.sh` checks the Grok CLI and credential only for grok (or unset), and the build-step budget log and dry-run wording name the provider. The two runbooks no longer say the build foreman always runs through Grok. Tests: new foreman cases in `scripts/test-watcher-provider.sh` and `scripts/test-watcher-preflight.sh`; the maintainer-approved flip of `unprepared-claudecode-needs-grok` and `unprepared-opencode-needs-grok` (issue #405, 2026-12-04), no other existing assertion changed (#405).

## 2026-12-04 (compose watcher)

### Added

- `containers/watcher/`: one Docker Compose project that runs both watcher lanes (`watcher-main`, `watcher-build`) from one image, with a Docker-in-Docker sidecar for station containers, the egress proxy on an internal network, named state volumes, and a bot-only entrypoint that exits non-zero without a `ghs_` installation token or a passing `scripts/watcher-preflight.sh`. `scripts/test-watcher-compose.sh` tests it; `docs/runbooks/compose-watcher.md` is the runbook (#569).

## 2026-12-04 (claude back-end prompt in the container)

### Fixed

- `scripts/run-work-order.sh` with `FACTORY_PROVIDER=claudecode` failed inside the builder container: the prompt file, a sibling of the clone, was not mounted, and the host-resolved `claude` path is not in the station image. The prompt is now mounted read-only at its own path (still outside the clone, so never committed), and the container runs the image's own `claude` by name; the host `command -v` check stays for early failure. New case `claude-container-prompt-mounted` in `scripts/test-run-work-order-llm.sh` uses a fake container runtime. Existing tests: added a case only, no assertion changed (#506).

## 2026-12-04 (one watcher script)

### Changed

- `scripts/watcher/watch.new.sh` is now a 6-line wrapper that runs `scripts/watcher/watch.sh` with `LANE=build`, replacing a 6,000-line copy that differed in two places. The main lane in `watch.sh` now skips `step_build` while `watch-build.lock` is held (the one behaviour the copy had); the CodeRabbit resume path keeps the `watch.sh` order (skip a head CodeRabbit already reviewed before the pause check). The runbook, watcher README and `swap-early.sh` say so (#520).

## 2026-12-04 (risk-tier review fixes)

### Fixed

- The `scripts/pr-status.sh` pulls-files fallback now treats a 3000-file list as `tier=high`, matching GitHub's pagination cap, and counts file records before expanding rename names. A smaller complete list is still classified normally. TSV escapes from the compare and pulls `@tsv` filters are decoded before a path is classified, so a tab in a filename cannot hide an auth or secret name. `scripts/risk-tier.sh` matches secret and auth names against a lowercase copy of the path, so `docs/SECRETS.md` is `high`; `metrics/author-notes.md` stays `low`. New cases in `scripts/test-risk-tier.sh` and `scripts/test-pr-status.sh` cover the 3000-file cap, uppercase secret names, and `@tsv` output from both the compare and pulls filters. Existing tests: added cases only, no assertion changed (#558).

## 2026-12-03 (path-based pull request risk tier)

### Added

- `scripts/risk-tier.sh` reads NUL-delimited changed paths and prints `low`, `medium` or `high`. The highest path wins. `high` is anything `scripts/protected-paths.sh` prints, plus `scripts/watcher/`, `containers/`, `adapters/`, and paths that name secrets or auth handling. `low` is only paths under `metrics/`, `audits/`, `postmortems/` or `docs/`, or `CHANGELOG.md`, and only when nothing under `.github/` or `agents/` changed. Anything else, including an empty path list, is `medium`. The tier is advisory ordering only: it never merges, never labels `factory:merge` and never skips review. It is computed from the factory's own checkout of the default branch, not from files in the pull request. `scripts/pr-status.sh` adds `tier=<low|medium|high>` on each pull request line, from that pull request's changed files (both names, for a rename). `agents.merge` is unchanged. New `scripts/test-risk-tier.sh` and new cases in `scripts/test-pr-status.sh` (#558).

## 2026-12-03 (review-wait tail)

### Added

- `scripts/factory-pr-metrics.sh` adds the review-wait tail beside the median. `time to first human review p75 hours` is the nearest-rank 75th percentile of the same sample (rank `ceil(0.75 × n)`, counting from 1). With 1 pull request that is the only value. With 2 pull requests that is the slower of the two. An empty sample prints `n/a`. Hours use the same half-up rounding to one decimal place as the median. `time to first human review over 24h` counts sample waits strictly over 24 hours. A wait of exactly 24 hours is not counted, and omitted pull requests are not in the count. The comparison uses the unrounded duration.
- `scripts/pr-status.sh` prints `waiting=<hours>` for an open, non-draft pull request whose checks are green and that has no human review or issue comment yet. The verdict is `waiting-human` when that unrounded wait is over the threshold. The threshold is 24 hours, or `FACTORY_REVIEW_WAIT_HOURS` when that is set. The clock is the current UTC time, or `FACTORY_REVIEW_WAIT_NOW` when that is set. Drafts and pull requests whose checks are not green are not flagged. Bot-only activity (CodeRabbit, github-actions, dependabot, software-factory-line, and the same other bot marks) is still waiting. The check lives in its own function.
- Bot classification is one module, `scripts/author_is_bot.py`, imported by both scripts, so the two cannot keep different lists. The metrics workflow is unchanged: it already prints the script's stdout, so the new rows appear in the weekly snapshot without a workflow edit (#557).

## 2026-12-03 (ready gate reads both verdict forms)

### Fixed

- `scripts/ready-gate.sh` now reads the shorter independent-review verdict line, `**Independent review: PASS** on …`, as well as the `(after CodeRabbit)` form. A PASS in the short form was read as `unreadable`, so the gate refused pull requests whose head had a PASS (for example #452). `scripts/test-ready-gate.sh` adds `short-verdict-form-counts`. Existing tests: none changed (#512).

## 2026-12-02 (run-work-order.sh --push requires factory:building)

### Fixed

- `scripts/run-work-order.sh --push` now exits 8 before `git push` when the work order's issue is open and has neither `factory:building` nor `factory:blocked`, for example still `factory:ready`. The message names the issue and says to run `station-post.sh pickup` first; nothing is pushed and no pull request is opened. With `factory:building` or `factory:blocked` the behaviour is unchanged. New `building-guard-*` cases in `scripts/test-run-work-order.sh`; `stations/README.md` builder row notes the requirement (#563).

## 2026-12-02 (count factory:merge in the build in-flight cap)

### Fixed

- `count_open_in_flight()` in `scripts/watcher/watch.sh` and `scripts/watcher/watch.new.sh` counts an open issue labelled `factory:merge` together with `factory:building`, `factory:gate`, and `factory:review`. Each issue counts once, summed over the watcher's repos. A closed issue, or an open issue with another `factory:*` label, is not counted. When that count reaches `max_issues_in_flight`, only a new build claim stops, and the skip log shows the count split by label (`building N, gate N, review N, merge N`). Independent review, the fix path, gate, merge, and the CodeRabbit steps still run. `0` or an unset key still means no cap. `scripts/watcher/README.md` documents the key. The value stays in the local budget file and is not committed. New `scripts/test-watcher-in-flight.sh` (#556).

## 2026-12-02 (time to first human review)

### Added

- `scripts/factory-pr-metrics.sh` adds time to first human review to the weekly snapshot for pull requests opened in the UTC window. The median is hours from open to the first review or issue comment by a non-bot user, with the sample size and how many pull requests were omitted because they had no human review or comment. A user is a bot when GitHub marks them as a bot or their login ends with `[bot]` (`coderabbitai[bot]`, `software-factory-line[bot]`, `dependabot[bot]`, and GitHub Apps). The metrics workflow is unchanged. New cases in `scripts/test-factory-pr-metrics.sh` (#553).

### Fixed

- Bare known-bot logins count as bots even when `gh pr list` returns only `{ "login": "coderabbitai" }` (no `is_bot`, no `[bot]` suffix). The same rule covers `dependabot`, `github-actions`, and `software-factory-line`, compared case-insensitively, with or without a `[bot]` suffix. A comment from one of those logins seconds after open is not the first human event (#553).
- A GitHub App whose `gh pr list` comment author is only a bare login, and whose login is not a known-bot name, is still a bot when the issue-comment API reports `user.type` of `Bot`. A REST login ending in `[bot]` matches that bare login. The App's comment is not the first human event (#553).

## 2026-12-02 (short label dwell in weekly metrics)

### Fixed

- `scripts/factory-label-metrics.sh` reports median label dwell. "median lead time hours" stays rounded half away from zero to 0.1h, so a stay under about 3 minutes still prints 0.0. The table now also has "median lead time minutes", the same median rounded the same way to one decimal minute, so a 60 second `factory:review` stay prints 1.0. The script header states that the figure is unlabeled time minus the latest matching labeled time on that issue, and how the hour rounding works. Existing hour-column assertions are unchanged; the label-metrics tests add the minutes fixture and one new ~60s case (#552).

Entries before 2026-12-01 are in [docs/changelog-archive.md](docs/changelog-archive.md).
