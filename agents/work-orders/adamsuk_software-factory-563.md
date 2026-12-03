---
repo: adamsuk/software-factory
issue: 563
issue_repo: adamsuk/software-factory
title: "fix: require factory:building before run-work-order.sh pushes (#563)"
branch: factory/563-require-building-before-push
base: main
test_command: "bash scripts/test-run-work-order.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-02
---

## Goal

`scripts/run-work-order.sh --push` must refuse to push or open a PR for an open issue that lacks `factory:building` (for example still `factory:ready`, or no `factory:*` label). Today `set_gate_label` silently no-ops and `publish_pr` refuses only `factory:blocked`, so built work stays on `factory:ready`, which skews foreman pick and `max_issues_in_flight`.

## Acceptance criteria

- [ ] `--push` exits non-zero before `git push` when the work order's issue is open and has no `factory:building`. The message names the issue and says to run `station-post.sh pickup` first. Nothing is pushed and no PR is opened.
- [ ] With `factory:building` present, behaviour is unchanged: push, `factory:building` -> `factory:gate`, PR opened.
- [ ] With `factory:blocked` present, behaviour is unchanged (no label change, no PR).
- [ ] New cases in `scripts/test-run-work-order.sh` cover ready, no label, building and blocked; the ready and no-label cases fail without the guard. No existing assertion is changed.
- [ ] `stations/README.md` builder row states that the wrapper requires `factory:building`. `agents/grok-build.md` is protected and is not edited.

## Likely files

- `scripts/run-work-order.sh`
- `scripts/test-run-work-order.sh`
- `stations/README.md`
- `CHANGELOG.md`

Reconstructed after the build (the foreman did not commit a work order); PR #564.
