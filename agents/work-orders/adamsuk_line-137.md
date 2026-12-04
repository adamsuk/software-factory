---
repo: adamsuk/line
issue: 137
issue_repo: adamsuk/line
title: "docs: faster human lane for low-risk changes in path-risk (#137)"
branch: factory/137-path-risk-lane
base: main
test_command: "npm run typecheck && npm run lint && npm run test:factory"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-02
---

## Goal

Extend the existing Review `path-risk` row (keep Cutting edge, Review, Next) with what is new: shape work so risk concentrates (small changes, risky lines in one focused PR); the low-risk lane is a faster human approval, not no approval; read tier rules from the base branch, bind approval to the exact commit, and withdraw it on a new push; if a model helps classify, it only scores and fixed rules decide the lane, tested so that no change needing a person lands in the low lane. State the conflict: Daylight approves its low lane automatically, and Line does not adopt that part, because a named person approves every change. Add the source to Further reading and `src/factory/model.ts`.

## Acceptance criteria

- [ ] The `path-risk` row in the README and in `src/factory/model.ts` includes the four points and the Daylight conflict note, and stays Cutting edge, Review, Next.
- [ ] The Daylight source (28 October 2026) is added to Further reading and `src/factory/model.ts`; the existing AWS citation is reused, not duplicated as a new invented source. Dated notes; new collapsible sections start collapsed.
- [ ] A dated `CHANGELOG.md` entry records what changed, why, the sources, and the PR link.
- [ ] `npm run typecheck && npm run lint && npm run test:factory` passes. Existing assertions are not changed, weakened or removed. The protected audit-cap test is not edited. New assertions, if any, are additive only.

## Out of scope

Implementing `risk-tier.sh` or changing factory merge rules (software-factory #558). Auto-approving a low lane. Workflows, lockfiles, and the protected audit-cap test.

## Protected paths

Do not change the protected audit-cap test. Do not edit `.github/workflows/**` or lockfiles. If an existing test must be weakened or rewritten rather than extended additively, stop and report to the maintainer.

Reconstructed after the build from the triage comment (the original work order was never written); adamsuk/line#140.
