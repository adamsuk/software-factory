---
repo: adamsuk/software-factory
issue: 506
issue_repo: adamsuk/software-factory
title: "fix: claude back-end prompt and binary inside the builder container (#506)"
branch: factory/506-claude-container-prompt
base: main
test_command: "bash scripts/test-run-work-order.sh && bash scripts/test-run-work-order-llm.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

Make the `FACTORY_PROVIDER=claudecode` back-end of `scripts/run-work-order.sh` run end to end inside the builder container.

## Acceptance criteria

- [ ] The claude prompt file is written to a path inside a mounted volume (inside `$dir`, or a dedicated read-only mount), so the container can read it.
- [ ] The container runs the image's own `claude` (by name, not the host `command -v` path); the host check can stay for early failure.
- [ ] A new test in `scripts/test-run-work-order.sh` (or `test-run-work-order-llm.sh`) uses a fake container runtime and asserts the prompt file path is under a mounted `--volume`. It must fail on the current code.
- [ ] Do not leave the prompt file in the clone's tracked or committed content (keep it out of the pushed diff).
- [ ] Existing tests still pass; test_command from `.github/factory.yml`; add a CHANGELOG entry.

## Out of scope

grok and opencode back-ends, changing the station image, other container mounts.

## Likely files

- `scripts/run-work-order.sh`
- `scripts/test-run-work-order-llm.sh`
- `CHANGELOG.md`

Reconstructed after the build (the foreman did not commit a work order); PR #576.
