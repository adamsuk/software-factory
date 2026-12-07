---
repo: adamsuk/software-factory
issue: 583
issue_repo: adamsuk/software-factory
title: "fix: let builds that only append tests past the protected-path check (#583)"
branch: factory/583-allow-appended-tests
base: main
test_command: "bash scripts/test-run-work-order.sh && bash scripts/test-protected-paths.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

`scripts/run-work-order.sh` must not stop a build (exit 4) when an existing test file only gains added lines and no added line focuses or skips tests, as AGENTS.md §5 allows new tests. Everything else stays a hit.

**Acceptance criteria:**
- [ ] A modified test file with only added lines and no focus/skip marker (`.only(`, `.skip(`, `xit(`, `xdescribe(`, `test.todo(`, `skip:`, `@pytest.mark.skip`, `@unittest.skip`, `t.Skip(`) is not a hit; anything else still exits 4.
- [ ] Deleted and renamed test files, and every `scripts/protected-paths.sh` path, stay hits.
- [ ] New cases in `scripts/test-run-work-order.sh`: appended-only passes (fails on current code); a deleted or changed line exits 4; an appended `.only(`/`.skip(` exits 4.
- [ ] No existing assertion changed; existing tests pass; CHANGELOG entry (dated, Europe/London).

**Out of scope:** parsing test bodies; the `Test assertions` CI check; AGENTS.md.

**Protected paths:** none expected (adding tests only; do not alter existing assertions).

Reconstructed after the build (the foreman did not commit a work order); PR #584.
