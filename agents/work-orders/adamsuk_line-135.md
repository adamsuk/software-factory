---
repo: adamsuk/line
issue: 135
issue_repo: adamsuk/line
title: "docs: cap open agent PRs to review capacity in review-capacity (#135)"
branch: factory/135-review-capacity-cap
base: main
test_command: "npm run typecheck && npm run lint && npm run test:factory"
changelog: true
merge_allowed: false
review_bot: coderabbit
attempt: 1
created: 2026-12-02
---

## Goal

Extend the existing Review `review-capacity` row (do not split it into a second row) so it states a mechanism, not only a principle: cap open agent PRs that are waiting for a person, sized from how many reviewers actually review well in a day, and only pull new work while under the cap; at the cap, finish open work (fix comments, self-review, write intent and evidence, split oversized changes) instead of starting more; lower the cap when PRs sit unread for a day, and do not raise it because agents are idle or because AI first-pass review ran. Keep the row Cutting edge. Say plainly that the WIP idea is DORA-backed but applying it to agents rests on a practitioner post and a survey, and that no source found shows a cap shortens agent PR wait. Add the three sources to Further reading and `src/factory/model.ts`.

## Acceptance criteria

- [ ] The `review-capacity` row in the README and in `src/factory/model.ts` includes the three mechanism points and the evidence caveat, and stays Cutting edge.
- [ ] The three sources (DORA WIP limits; Mawer, 14 September 2026; Newman et al., arXiv 2611.18939, November 2026) are added to Further reading and `src/factory/model.ts`, with dated notes, and new Further reading collapsible sections start collapsed.
- [ ] A dated `CHANGELOG.md` entry records what changed, why, the sources, and the PR link.
- [ ] `npm run typecheck && npm run lint && npm run test:factory` passes. Existing assertions are not changed, weakened or removed. The protected audit-cap test is not edited. New assertions, if any, are additive only.

## Out of scope

Implementing the cap in factory tooling (software-factory #556). Other Line rows, except this one. Workflows, lockfiles, and the protected audit-cap test.

## Protected paths

Do not change the protected audit-cap test. Do not edit `.github/workflows/**` or lockfiles. If an existing test must be weakened or rewritten rather than extended additively, stop and report to the maintainer.

Reconstructed after the build from the triage comment (the original work order was never written); adamsuk/line#138.
