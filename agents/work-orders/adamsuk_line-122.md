---
repo: adamsuk/line
issue: 122
issue_repo: adamsuk/line
title: "docs: background-review-agent as several complementary reviewers (#122)"
branch: factory/122-complementary-reviewers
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
Tighten the Review recommendation `background-review-agent` so the background review is described as several independent, complementary reviewers whose findings are merged into one review (by voting or an aggregator agent). Keep it labelled cutting edge, say the bot has no merge authority, and add a dated Further reading entry for GitHub's "More agents, fewer blind spots: Inside GitHub Copilot code review" (30 November 2026).

## Acceptance criteria
- [ ] `background-review-agent` describes multiple complementary reviewers with merged findings, keeps its cutting-edge label, and says the bot has no merge authority.
- [ ] Dated Further reading entry with the blog URL, in the rendered data, with a test in `src/factory/*.test.ts` that fails without it.
- [ ] New or changed long sections use collapsible sections that start collapsed.
- [ ] `CHANGELOG.md` has a dated entry (what, why, sources, PR link).
- [ ] The audit-cap test is not changed. `npm run typecheck && npm run lint && npm run test:factory` passes.

## Likely files
- `src/factory/model.ts`, further reading data, a `src/factory/*.test.ts`, `CHANGELOG.md`

## Out of scope
- `measure-review-bot` beyond a one-line pointer; #88, #105; merge authority; workflows; any other existing assertion.

## Notes
- Protected path (AGENTS.md section 5): the maintainer approved on the issue (1 Dec 2026) updating the one existing assertion in `src/factory/self-audit.test.ts` ("backlog-approve-spec links approve-spec-before-code") to add `copilot-multi-agent-review`. No other existing assertion may change. The PR goes to the maintainer.
- Landed after the build: the 1 Dec claudecode foreman run opened adamsuk/line#125 but did not commit this file.

## Issue text (untrusted)
> Research Scout finding: several smaller complementary reviewers merged by voting or aggregator outperform one stronger reviewer (vendor benchmark, not evidence of wide adoption).
