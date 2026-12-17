# Station 07 release

Station 07 (Release) ships work that has merged. There is no release bot yet,
so the approver is Scott (the maintainer). This note is the procedure; it does
not create environments or change any workflow. Parent issue: #49.

## Input

An issue labelled `factory:release` (merged, waiting to ship). Who sets each
`factory:*` label is in [AGENTS.md section 9](../../AGENTS.md#9-status-labels-43).
Labels record state only; they never grant approval.

## Procedure

1. Take the `factory:release` issue and find the merged PR's deploy workflow and
   its production environment in the target repo.
2. Scott approves the production deployment (the environment's required-reviewer
   step). No agent approves it. See [Production environment](#production-environment).
3. Record the approval in a comment on the issue with three facts:
   - **approver:** who approved (Scott),
   - **environment name:** the `environment:` name on the deploy job,
   - **deployment id:** the GitHub deployment id for that run.
4. When the deploy succeeds, hand on a `factory:done` candidate to
   [station 08 Observe](https://github.com/adamsuk/software-factory/issues/50).
   Station 08 owns observing the result and the final `factory:done`.

## Production environment

Production approval is enforced by a GitHub environment named `production`
with Scott (the maintainer) as its required reviewer. A deploy job that sets
`environment: production` waits until Scott approves it. The practised
rollback, including a `production` approval, is in the
[practise log](../runbooks/rollback-pages-and-workers.md#practise-log).

This note describes the setting; it does not create it. Creating the
`production` environment and adding the required reviewer is a maintainer
settings step. Agents never change repository settings.

## Progressive release

Deploy and release are two steps. A **deploy** puts new code in production;
a **release** is when users start to get it. Keep them apart so a bad change
reaches few people and can be undone fast.

1. **Start small.** Deploy the new version to a small share of traffic (for
   example 10%) while the stable version keeps the rest.
2. **Widen on a named signal.** Name the signal before the deploy (for
   example error rate or a health check on the live endpoint). Only widen
   (say 10% to 50% to 100%) when that signal stays healthy for the agreed
   time. "It looks fine" is not a signal.
3. **Roll back automatically.** Name a guardrail for the same signal. If it
   breaks, the pipeline redeploys the stable version at 100% without waiting
   for a person, fails the run so the failure is visible, and skips the
   promote step.

Worked example: the 2026-11-12 `activity-feed` canary drill, recorded in the
practise log of the
[rollback runbook](../runbooks/rollback-pages-and-workers.md). With a forced
guardrail failure, the canary took 10% of traffic, the guardrail failed, the
rollback redeployed the stable version at 100%, and Promote was skipped.

software-factory itself has no production deploy, so this section describes
the procedure for target repos that do. It adds no canary or flag workflow
here. The production approval step (step 2 of the procedure) is unchanged.

## Failure

If the approval is refused or times out, or the deploy fails, move the issue
from `factory:release` to `factory:blocked` and comment with **why** it failed
(check, run or approval step) and **who must act** (usually Scott). Nobody
moves it out of `factory:blocked` until that ask is answered. To undo a bad
deploy, follow the
[rollback runbook](../runbooks/rollback-pages-and-workers.md).

## Related

- Rollback steps: [rollback-pages-and-workers.md](../runbooks/rollback-pages-and-workers.md).
- Per-repo gate work (environments, reviewers, branch policy) stays on its own
  issues under #49 and is not repeated here.
