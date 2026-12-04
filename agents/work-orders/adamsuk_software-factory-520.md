---
repo: adamsuk/software-factory
issue: 520
issue_repo: adamsuk/software-factory
title: "refactor: collapse watch.new.sh into watch.sh, one script on LANE (#520)"
branch: factory/520-collapse-watch-new
base: main
test_command: "shellcheck scripts/*.sh adapters/*/run.sh && bash scripts/test-adapters.sh && bash scripts/test-check-test-assertions.sh && bash scripts/test-factory-flagged.sh && bash scripts/test-run-work-order.sh && bash scripts/test-run-work-order-llm.sh && bash scripts/test-station-run.sh && bash scripts/test-wait-for-review-bot.sh && bash scripts/test-research-brief.sh"
setup_command: ""
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal
Collapse `scripts/watcher/watch.new.sh` (a near-identical 6,000-line copy of
`watch.sh`) into `watch.sh`, so one script serves both watcher lanes and
branches on `LANE`. Reconcile the two known differences (the CodeRabbit resume
path and the main loop's `step_build` call).

## Acceptance criteria
- [ ] `scripts/watcher/watch.new.sh` is at most 10 lines, or removed, with `scripts/watcher/swap-early.sh` and `docs/runbooks/local-watcher.md` updated to match
- [ ] `scripts/test-watcher-builds-off.sh` exits zero
- [ ] `scripts/test-watcher-cr-size.sh` exits zero
- [ ] `scripts/test-ir-verdict-parse.sh` exits zero
- [ ] `scripts/test-watcher-tree.sh` exits zero
- [ ] a new case in `scripts/test-watcher-env.sh` shows `LANE=build` skips the main-lane steps and `LANE=main` skips `step_build` while `watch-build.lock` is held
- [ ] the `tests` job in `.github/workflows/lint.yml` exits zero

## Notes
- Built by the foreman station (`claudecode` provider) in adamsuk/software-factory#572.
  The station did not commit this work order; it was reconstructed from the
  issue and the PR afterwards, per `stations/run-factory.md` step 3.
- Protected paths: yes. Existing tests change, because they read `watch.new.sh`
  as a second full copy. Needs the maintainer (AGENTS.md section 5).
