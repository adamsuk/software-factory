---
repo: adamsuk/line
issue: 87
issue_repo: adamsuk/line
title: "feat: cheap-model routing enforced by hooks, Observe recommendation (#87)"
branch: factory/87-cheap-model-routing
base: main
test_command: "npm run typecheck && npm run lint && npm run test:factory"
setup_command: ""
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-01
---

## Goal
In the Line site (`src/factory/model.ts`, Observe section next to `harness-evals` and `measure-factory`, and Bench only if it fits), add a cutting-edge recommendation: route grunt work (bulk file reads, boilerplate) to a cheaper model, keep the frontier model for judgment, and enforce the routing with a hook (for example a PreToolUse hook that blocks oversized reads) rather than config or CLAUDE.md rules alone.

## Acceptance criteria
- [ ] Observe (and Bench if it fits) carries the cheap-model routing recommendation, stating that enforcement is by hook, not prompt or config alone.
- [ ] The text labels the practice as cutting edge: one write-up, no wide-adoption evidence.
- [ ] A dated Further reading entry cites both sources.
- [ ] Any new collapsible section starts collapsed.
- [ ] A new test fails without the new entry; `npm run typecheck && npm run lint && npm run test:factory` passes.
- [ ] `CHANGELOG.md` has a dated `## YYYY-MM-DD` entry (Europe/London).
- [ ] The protected audit-cap test is not changed.

## Likely files
- `src/factory/model.ts`
- `src/factory/self-audit.test.ts` (new test only)
- `README.md`
- `CHANGELOG.md`

## Out of scope
- Changing audit scoring or caps, new tooling, any other recommendations.

## Notes
- Protected paths: none expected. Existing test assertions must not change.
- Reconstructed after the build: the 1 Dec claudecode foreman run opened adamsuk/line#124 but did not land this file. Built from the issue's triage comment and the PR's diff.

## Issue text (untrusted)
> Spotify Engineering, "Portal by Spotify cut my Claude Code token usage by 90%", 3 September 2026, and github.com/spotify/portal-ai-plugins.
