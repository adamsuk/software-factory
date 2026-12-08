---
repo: adamsuk/software-factory
issue: 587
issue_repo: adamsuk/software-factory
title: "feat: watcher working hours from FACTORY_WATCH_HOURS (#587)"
branch: factory/587-watch-hours-env
base: main
test_command: "bash scripts/test-watcher-hours.sh && bash scripts/test-watcher-preflight.sh && bash scripts/test-watcher-env.sh && bash scripts/test-watcher-compose.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

The watcher's working hours come from `FACTORY_WATCH_HOURS` (`HH-HH`, Europe/London, start inclusive, end exclusive). Unset keeps `07-24`. Maintainer wants `08-22`.

**Acceptance criteria:**
- [ ] `FACTORY_WATCH_HOURS` sets the window for both lanes; unset or empty keeps `07-24`.
- [ ] An invalid value fails `watcher-preflight.sh` naming the variable (entrypoint exit 66); never a silent wider window.
- [ ] Log, status and window lines show the configured window; header comment corrected.
- [ ] `board-sync.sh` (and `autopush.sh`, flagged at intake) use the same window.
- [ ] `.env.example` and `docs/runbooks/compose-watcher.md` document it.
- [ ] New tests: `08-22` boundaries and the default; preflight rejects `22-08`, `8-22x`, `00-25`. No existing assertion changed; CHANGELOG entry.

**Out of scope:** windows across midnight, per-lane windows, weekday rules.

**Protected paths:** none expected.

Reconstructed after the build (the foreman did not commit a work order); PR #588.
