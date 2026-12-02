---
repo: adamsuk/line
issue: 88
issue_repo: adamsuk/line
title: "docs: keep AI reviewers advisory until measured (#88)"
branch: factory/88-advisory-reviewers
base: main
test_command: "npm run typecheck && npm run lint && npm run test:factory"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-11-28
---

## Goal
Tighten Line's Review/Gate guidance with two points from Daniel Vacic, "How We Run Our Software Factory (and What Broke)" (The Growth Project, 7 November 2026; cutting edge, one operator, not wide adoption): (1) keep an AI reviewer advisory, not a required merge check, until it has been measured on known defects; (2) author-spawned helper agents or a review panel the author started do not count as independent clearance. Add the source, with the "Guardrails, not instructions" point, to Further reading.

## Acceptance criteria
- [ ] `measure-review-bot` (or a sibling cutting-edge recommendation) says to keep the bot advisory until measured on known defects.
- [ ] `human-approves` (or a sibling recommendation) says author-spawned helpers or review panels do not count as independent clearance.
- [ ] A dated Further reading entry for the 7 November 2026 source, labelled cutting edge, including "Guardrails, not instructions".
- [ ] New sections or collapsibles start collapsed.
- [ ] A dated `CHANGELOG.md` entry (Europe/London date) says what changed, why and the source.
- [ ] A test in `src/factory/*.test.ts` fails without the new text or ids.
- [ ] `npm run typecheck && npm run lint && npm run test:factory` passes.

## Notes
- The maintainer approved on 28 November 2026 that this ticket may add tests to `src/factory/self-audit.test.ts`, additive only (no edits or deletions of existing tests). Touches a test file, so it goes to the maintainer to approve and merge.
- Built in adamsuk/line#119. This work order was reconstructed after the build from the issue's triage comment and the PR, because the original was never committed (the work-order paperwork gap in `stations/run-factory-quirks.md`).
