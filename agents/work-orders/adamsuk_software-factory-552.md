---
repo: adamsuk/software-factory
issue: 552
issue_repo: adamsuk/software-factory
title: "fix: make short factory:review label dwell visible in weekly metrics (#552)"
branch: factory/552-review-lead-time
base: main
test_command: "bash scripts/test-factory-label-metrics.sh && bash scripts/test-factory-pr-metrics.sh && bash scripts/test-factory-delivery-metrics.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-02
---

## Goal

Make the weekly label-metrics table tell the truth about short `factory:review` stays, and confirm the other two metrics scripts measure what their names say. Do not touch `.github/workflows/**`.

The 0.0h `factory:review` median is label dwell from `scripts/factory-label-metrics.sh` (unlabeled time minus the latest matching labeled time, rounded half-away-from-zero to one decimal hour). Sampled stays are 60–87s, which becomes 0.0h. That is not a same-timestamp add/remove bug. Waiting to merge is a separate `factory:merge` dwell.

## Acceptance criteria

- [ ] `scripts/factory-label-metrics.sh` header documents that "median lead time hours" is label dwell, how matching works, and the 0.1h rounding (so stays under about 3 minutes print as 0.0).
- [ ] Short stays are visible in the script's markdown without changing the existing one-decimal-hour values or their tests: add a `median lead time minutes` column (or an equivalent extra figure). A ~60s `factory:review` dwell must show a non-zero minutes (or finer) value. Existing hour-column assertions stay unchanged.
- [ ] New case in `scripts/test-factory-label-metrics.sh` for a ~60s `factory:review` dwell; it fails without the new figure. Additive tests only: do not change, weaken, skip or remove any existing assertion.
- [ ] Headers of `scripts/factory-pr-metrics.sh` and `scripts/factory-delivery-metrics.sh` match the metrics they print. If they already match, leave those files untouched (comment-only edits only if a header is wrong).
- [ ] `CHANGELOG.md` dated entry (2026-12-02, Europe/London). No `.github/workflows/**` edits.

## Likely files

- `scripts/factory-label-metrics.sh`
- `scripts/test-factory-label-metrics.sh`
- `CHANGELOG.md`
- `agents/work-orders/adamsuk_software-factory-552.md` (include this work order)

## Out of scope

- Adding time-to-first-human-review (that is #553).
- Editing `.github/workflows/metrics.yml` or any other protected path (AGENTS.md §5).
- Changing existing test assertions, even if you would rather switch the hours column to two decimal places.

## Issue text (untrusted)

> Median time in factory:review often prints 0.0h. It comes from scripts/factory-label-metrics.sh as label dwell rounded to 0.1h; sampled stays were 60-87s, not a same-moment add/remove. Document the definition and rounding, and/or report a finer unit so short stays are visible. Confirm factory-pr-metrics.sh and factory-delivery-metrics.sh match their names. Do not change .github/workflows/**. Additive tests only.
