---
repo: adamsuk/line
issue: 136
issue_repo: adamsuk/line
title: "docs: measure time to first human review and report the tail (#136)"
branch: factory/136-review-wait-observe
base: main
test_command: "npm run typecheck && npm run lint && npm run test:factory"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-02
---

## Goal

Add a new Observe row (Cutting edge, Next), next to the row on measuring change failure rate, rework and recovery time, that defines how to measure review wait so it cannot be gamed or misread. Point the Review `review-capacity` row at the new row. Add the sources to Further reading and `src/factory/model.ts`.

## Acceptance criteria

- [ ] A new Observe row states: time to first human review runs from PR opening (or leaving draft) to the first human review or comment, and CI and review bots do not count; wait before pickup is kept apart from active review time; the tail is reported beside the median (for example p75, or the share still unread after a day), with that tail advice marked as the guide's own, not a claim from the sources; agent-authored and human-authored PRs are split so the gap is visible.
- [ ] The `review-capacity` row points at the new row. The new row is Cutting edge, Observe, Next.
- [ ] The sources (LinearB 2026 benchmarks / AI code review bottleneck, page updated November 2026; Kraishan, arXiv 2609.17598, 12 September 2026; DX Q3 2026 as context already cited) are added to Further reading and `src/factory/model.ts` as needed, with dated notes, and new collapsible sections start collapsed.
- [ ] A dated `CHANGELOG.md` entry records what changed, why, the sources, and the PR link.
- [ ] `npm run typecheck && npm run lint && npm run test:factory` passes. Existing assertions are not changed, weakened or removed. The protected audit-cap test is not edited. New assertions, if any, are additive only.

## Out of scope

Implementing the factory metrics or waiting-human flag (software-factory #557). Workflows, lockfiles, and the protected audit-cap test.

## Protected paths

Do not change the protected audit-cap test. Do not edit `.github/workflows/**` or lockfiles. If an existing test must be weakened or rewritten rather than extended additively, stop and report to the maintainer.

Reconstructed after the build from the triage comment (the original work order was never written); adamsuk/line#139.
