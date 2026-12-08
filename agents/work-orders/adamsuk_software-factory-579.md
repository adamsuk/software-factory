---
repo: adamsuk/software-factory
issue: 579
issue_repo: adamsuk/software-factory
title: "fix: skip host CLI check when the container image is set (#579)"
branch: factory/579-container-image-skips-host-cli
base: main
test_command: "bash scripts/test-run-work-order.sh && bash scripts/test-run-work-order-llm.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

`resolve_llm_backend` in `scripts/run-work-order.sh` must not require the provider CLI (claude, opencode or grok) on the calling host's `PATH` when `FACTORY_CONTAINER_IMAGE` is set, since the builder always runs inside that image. Unblocks builds in the compose watcher (#569, #405).

**Acceptance criteria:**
- [ ] With `FACTORY_CONTAINER_IMAGE` set and no CLI on PATH, claudecode, opencode and grok all get past CLI resolution (fake container runtime invoked); the claudecode case fails on current code.
- [ ] With the image unset and no CLI, the run still exits 2 naming the CLI.
- [ ] New cases in `scripts/test-run-work-order.sh` or `scripts/test-run-work-order-llm.sh`; no existing assertion changed; existing tests pass.
- [ ] CHANGELOG entry (dated, Europe/London).

**Out of scope:** installing a model CLI in the watcher image; the opencode prompt-mount bug (#577).

**Protected paths:** none expected (adding tests only; do not alter existing assertions).

Reconstructed after the build (the foreman did not commit a work order); PR #580.
