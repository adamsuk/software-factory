---
repo: adamsuk/software-factory
issue: 553
issue_repo: adamsuk/software-factory
title: "feat: add time-to-first-human-review to weekly PR metrics (#553)"
branch: factory/553-time-to-first-human-review
base: main
test_command: "bash scripts/test-factory-pr-metrics.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-02
---

## Goal

Add a time-to-first-human-review metric to the weekly snapshot, implemented in `scripts/factory-pr-metrics.sh` so `.github/workflows/metrics.yml` does not need to change.

## Acceptance criteria

- [ ] `scripts/factory-pr-metrics.sh` output includes time-to-first-human-review as a median in hours, the number of PRs in the sample, and the number omitted because they had no human review or comment.
- [ ] The script header defines: start = PR opened; first human event = first review or issue comment by a non-bot user; a user is a bot if GitHub marks them as a bot or their login ends with `[bot]` (including `coderabbitai[bot]`, `software-factory-line[bot]`, `dependabot[bot]`, and GitHub Apps). Human reviews and human issue comments both count. PRs with no human review or comment are omitted from the median and counted separately.
- [ ] `scripts/test-factory-pr-metrics.sh` has new cases: a human review, a human comment with no review, only-bot activity (omitted), and a bot comment that must not count as first review. They fail without the change. Additive tests only: do not change, weaken, skip or remove any existing assertion.
- [ ] `.github/workflows/**` is untouched. `CHANGELOG.md` dated entry (2026-12-02, Europe/London).

## Likely files

- `scripts/factory-pr-metrics.sh`
- `scripts/test-factory-pr-metrics.sh`
- `CHANGELOG.md`
- `agents/work-orders/adamsuk_software-factory-553.md` (include this work order)

## Out of scope

- Changing `scripts/factory-label-metrics.sh` or the 0.0h factory:review reporting (that is #552).
- Editing `.github/workflows/metrics.yml` or any other protected path (AGENTS.md §5).
- Changing existing test assertions.

## Issue text (untrusted)

> Add time-to-first-human-review to the weekly snapshot: from PR opened to the first review or comment by a non-bot user. Prefer implementing it in scripts/factory-pr-metrics.sh so the metrics workflow does not change. Report median hours plus sample size and how many PRs were omitted. Additive tests only.
