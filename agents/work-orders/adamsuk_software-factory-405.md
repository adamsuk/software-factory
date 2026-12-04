---
repo: adamsuk/software-factory
issue: 405
issue_repo: adamsuk/software-factory
title: "feat: route the build foreman through the provider seam (#405)"
branch: factory/405-foreman-provider-seam
base: main
test_command: "bash scripts/test-watcher-provider.sh && bash scripts/test-watcher-preflight.sh && bash scripts/test-watcher-env.sh && bash scripts/test-watcher-fence.sh"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-04
---

## Goal

Route the watcher's `foreman` (build) call site in `scripts/watcher/watch.sh` through the provider seam, so it follows `FACTORY_PROVIDER` (grok, claudecode, opencode) with the same sandbox and deny rules for every provider. Piece 2 of 4 of #400; piece 1 (#404) is merged.

## Acceptance criteria
- [ ] `scripts/test-watcher-provider.sh` exits zero with a new case showing the foreman call site invokes a non-grok provider with no grok on PATH. The case fails without the change.
- [ ] A new case shows the grok command line for the foreman call site is unchanged when `FACTORY_PROVIDER` is unset or grok.
- [ ] `scripts/test-watcher-env.sh` and `scripts/test-watcher-fence.sh` exit zero.
- [ ] The tests job in `.github/workflows/lint.yml` exits zero.
- [ ] With `FACTORY_WATCHER_BUILDS` on, `scripts/watcher-preflight.sh` checks the Grok CLI and credential only when `FACTORY_PROVIDER` is grok or unset. For claudecode and opencode it checks only that provider's own CLI and credential.
- [ ] Build-step budget wording and logs no longer assume grok where the provider is not grok. Budget counts are unchanged.
- [ ] In `scripts/test-watcher-preflight.sh`, `unprepared-claudecode-needs-grok` and `unprepared-opencode-needs-grok` flip to expect a pass without a Grok credential. No other existing assertion changes. New cases show grok with builds on still requires a Grok credential.
- [ ] `docs/runbooks/local-watcher.md` and `docs/runbooks/compose-watcher.md` no longer say the build foreman always runs through Grok.
- [ ] `CHANGELOG.md` has a dated entry. The PR body names the watcher test commands run by hand, since `agents.test_command` does not run them.

## Out of scope

The conflict and fix call sites (#406, #407). The opencode prompt-mount fix in `run-work-order.sh` (tracked separately, same bug as #506).

## Protected paths

`scripts/test-watcher-preflight.sh`: an existing-test change that the maintainer approved in the issue (2026-12-04) for exactly those two assertions (AGENTS.md §5). The PR body must say that nothing else in existing assertions changed. No CI, lockfile or agent-instruction paths are expected.

Reconstructed after the build (the foreman did not commit a work order); PR #578.
