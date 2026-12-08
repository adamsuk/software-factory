---
repo: adamsuk/software-factory
issue: 581
issue_repo: adamsuk/software-factory
title: "fix: git identity for compose watcher commits (#581)"
branch: factory/581-git-identity
base: main
test_command: "bash scripts/test-run-work-order.sh && bash scripts/test-watcher-compose.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

Compose watcher builds can commit: both lanes have a git identity, and `scripts/run-work-order.sh` checks the identity in the clone it commits in, before the builder runs. Unblocks builds in the compose watcher (#569, #579).

**Acceptance criteria:**
- [ ] Both compose watcher lanes have the `factory-watch` / `factory-watch@users.noreply.github.com` identity, set in the image or entrypoint; an operator-set identity is kept.
- [ ] `run-work-order.sh` exits 2 (same message) before the builder runs when the clone it commits in has no identity.
- [ ] New test: no global identity, caller directory with a local identity, exits 2 before the builder runs; fails on current code. Compose tests check the identity is set.
- [ ] No existing assertion changed; existing tests pass; CHANGELOG entry (dated, Europe/London).

**Out of scope:** commit signing; changing the push identity.

**Protected paths:** none expected (adding tests only; do not alter existing assertions).

Reconstructed after the build (the foreman did not commit a work order); PR #582.
